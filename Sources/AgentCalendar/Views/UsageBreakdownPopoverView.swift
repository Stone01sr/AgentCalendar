import SwiftUI
import AgentCalendarCore

struct HoverBreakdownTarget: Equatable {
    let hoverKey: String
    let accountId: String
    let accountLabel: String
    let provider: Provider
    let windowType: WindowType
    let usedPercent: Double
    let costUsd: Double
    let totalTokens: Int64
    let breakdown: [UsageBreakdownSlice]
    let untrackedBaselinePercent: Double
    let startDate: Date?
    let endDate: Date?
    let isCurrentCycle: Bool

    static func fromWindow(
        accountId: String,
        accountLabel: String,
        provider: Provider,
        window: AggregatedWindow
    ) -> HoverBreakdownTarget {
        let end = window.resetDate
        let start = end.map { $0.addingTimeInterval(-window.windowType.durationSeconds) }
        return HoverBreakdownTarget(
            hoverKey: "window::\(accountId)::\(window.windowType.rawValue)",
            accountId: accountId,
            accountLabel: accountLabel,
            provider: provider,
            windowType: window.windowType,
            usedPercent: window.usedPercent,
            costUsd: window.costUsd,
            totalTokens: window.totalTokens,
            breakdown: window.breakdown,
            untrackedBaselinePercent: window.untrackedBaselinePercent,
            startDate: start,
            endDate: end,
            isCurrentCycle: true
        )
    }

    static func fromTimelineCycle(
        account: AggregatedAccountCard,
        windowType: WindowType,
        cycle: TimelineCycle
    ) -> HoverBreakdownTarget {
        HoverBreakdownTarget(
            hoverKey: "cycle::\(account.id)::\(cycle.id)",
            accountId: account.id,
            accountLabel: account.accountLabel,
            provider: account.provider,
            windowType: windowType,
            usedPercent: cycle.usedPercent,
            costUsd: cycle.costUsd,
            totalTokens: cycle.totalTokens,
            breakdown: cycle.breakdown,
            untrackedBaselinePercent: cycle.untrackedBaselinePercent,
            startDate: cycle.startDate,
            endDate: cycle.endDate,
            isCurrentCycle: cycle.isCurrent
        )
    }
}

struct UsageBreakdownPopoverView: View {
    let target: HoverBreakdownTarget

    nonisolated static let panelSize = CGSize(width: 264, height: 192)

    private var isDaily: Bool {
        target.windowType == .d7
    }

    private var useSpendMetric: Bool {
        target.breakdown.contains(where: { $0.costUsd >= 0.005 })
    }

    private var modeSubtitle: String {
        let kind: String
        if useSpendMetric {
            kind = isDaily ? "7d · 按天支出" : "5h · 按小时支出"
        } else {
            kind = isDaily ? "7d · 按天" : "5h · 按小时"
        }
        let range = DesignTokens.formatCycleRange(
            start: target.startDate,
            end: target.endDate,
            windowType: target.windowType
        )
        return range.isEmpty ? kind : "\(kind) · \(range)"
    }

    private var unitSuffix: String {
        isDaily ? "/天" : "/时"
    }

    private var peakConsumed: Double {
        target.breakdown.map(\.consumedPercent).max() ?? 0
    }

    private var peakSpend: Double {
        target.breakdown.map(\.costUsd).max() ?? 0
    }

    private var maxScaleValue: Double {
        if useSpendMetric {
            return Self.niceSpendCeiling(for: peakSpend)
        }
        let peak = peakConsumed
        let rounded = ceil(peak / 5.0) * 5.0
        return min(100.0, max(10.0, rounded))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerSection

            chartSection
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            footerSection
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: Self.panelSize.width, height: Self.panelSize.height, alignment: .topLeading)
        .background {
            ZStack {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                DesignTokens.popoverBg
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        }
        .preferredColorScheme(.dark)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(DesignTokens.dotColor(for: target.provider))
                    .frame(width: 6, height: 6)

                Text(target.accountLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(DesignTokens.formatUSD(target.costUsd))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .fixedSize()
            }

            HStack(spacing: 6) {
                Text(modeSubtitle)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("已用 \(formatPercent(target.usedPercent))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var chartSection: some View {
        let slices = target.breakdown
        if slices.isEmpty {
            VStack(spacing: 4) {
                Text("暂无分时段消耗记录")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DesignTokens.textMuted)
                Text("周期支出 \(DesignTokens.formatUSD(target.costUsd)) · \(DesignTokens.formatTokens(target.totalTokens)) tok")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.42))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let maxScale = maxScaleValue
            let isSpend = useSpendMetric
            let accent = DesignTokens.dotColor(for: target.provider)
            let barAreaHeight: CGFloat = 76
            let barWidth: CGFloat = slices.count >= 7 ? 8 : 10

            HStack(alignment: .bottom, spacing: 5) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(isSpend ? formatCompactUSD(maxScale) : "\(Int(maxScale))%")
                    Spacer(minLength: 0)
                    Text(isSpend ? formatCompactUSD(maxScale / 2.0) : "\(Int((maxScale / 2.0).rounded()))%")
                    Spacer(minLength: 0)
                    Text(isSpend ? "$0" : "0%")
                }
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.38))
                .frame(width: 26, height: barAreaHeight, alignment: .trailing)
                .padding(.bottom, 16)

                ZStack(alignment: .bottom) {
                    // Hairline horizontal reference gridlines
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.5)
                        Spacer(minLength: 0)
                        Rectangle()
                            .fill(Color.white.opacity(0.06))
                            .frame(height: 0.5)
                        Spacer(minLength: 0)
                        Rectangle()
                            .fill(Color.white.opacity(0.14))
                            .frame(height: 0.5)
                    }
                    .frame(height: barAreaHeight)
                    .padding(.bottom, 16)

                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(slices) { slice in
                            let rawValue = isSpend ? slice.costUsd : slice.consumedPercent
                            let threshold = isSpend ? 0.005 : 0.1
                            let labelThreshold = isSpend ? 0.01 : 0.5
                            let fraction = maxScale > 0 ? min(1.0, max(0.0, rawValue / maxScale)) : 0
                            let barHeight = rawValue >= threshold
                                ? max(3, barAreaHeight * CGFloat(fraction))
                                : 0

                            VStack(spacing: 3) {
                                Text(rawValue >= labelThreshold
                                    ? (isSpend ? formatCompactUSD(rawValue) : formatPercent(rawValue))
                                    : "")
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(
                                        slice.isCurrent
                                            ? Color.white.opacity(0.95)
                                            : Color.white.opacity(0.68)
                                    )
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .frame(height: 11)

                                ZStack(alignment: .bottom) {
                                    Color.clear
                                        .frame(height: barAreaHeight)

                                    if barHeight > 0 {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .fill(
                                                LinearGradient(
                                                    colors: [
                                                        accent.opacity(slice.isCurrent ? 1.0 : 0.85),
                                                        accent.opacity(slice.isCurrent ? 0.65 : 0.45)
                                                    ],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                )
                                            )
                                            .frame(width: barWidth, height: barHeight)
                                    } else if !slice.isFuture && slice.hasData {
                                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                                            .fill(Color.white.opacity(0.20))
                                            .frame(width: barWidth, height: 2)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: barAreaHeight)

                                HStack(spacing: 2) {
                                    if slice.isCurrent {
                                        Circle()
                                            .fill(DesignTokens.emeraldNow)
                                            .frame(width: 3, height: 3)
                                    }
                                    Text(slice.label)
                                        .font(.system(size: 8.5, weight: slice.isCurrent ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(
                                            slice.isCurrent
                                                ? DesignTokens.emeraldTick
                                                : (slice.isFuture ? Color.white.opacity(0.32) : Color.white.opacity(0.60))
                                        )
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                                .frame(height: 13)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 6) {
            if target.totalTokens > 0 {
                Text("\(DesignTokens.formatTokens(target.totalTokens)) tok")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(DesignTokens.textSecondary)
            } else if peakConsumed >= 0.5 {
                Text("峰值 \(formatPercent(peakConsumed))\(unitSuffix)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(DesignTokens.textSecondary)
            } else {
                Text("本周期刚启动")
                    .font(.system(size: 9))
                    .foregroundStyle(DesignTokens.textMuted)
            }

            Spacer(minLength: 4)

            if useSpendMetric {
                Text("峰值 \(formatCompactUSD(peakSpend))\(unitSuffix)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.48))
            } else if target.untrackedBaselinePercent >= 0.5 {
                Text("监测前 \(formatPercent(target.untrackedBaselinePercent))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.48))
            } else if target.totalTokens > 0 && peakConsumed >= 0.5 {
                Text("峰值 \(formatPercent(peakConsumed))\(unitSuffix)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.48))
            } else {
                Text("已用 \(formatPercent(target.usedPercent))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.48))
            }
        }
    }

    private func formatPercent(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded < 10 && abs(rounded - rounded.rounded()) >= 0.05 {
            return String(format: "%.1f%%", rounded)
        }
        return "\(Int(rounded.rounded()))%"
    }

    private func formatCompactUSD(_ value: Double) -> String {
        let v = max(0, value)
        if v >= 100 {
            return String(format: "$%.0f", v)
        }
        if v >= 10 {
            return abs(v - v.rounded()) < 0.05
                ? String(format: "$%.0f", v)
                : String(format: "$%.1f", v)
        }
        if v >= 1 {
            return abs(v - v.rounded()) < 0.05
                ? String(format: "$%.0f", v)
                : String(format: "$%.1f", v)
        }
        if v >= 0.01 {
            return String(format: "$%.2f", v)
        }
        return "$0"
    }

    private static func niceSpendCeiling(for peak: Double) -> Double {
        let p = max(0.2, peak)
        let candidates: [Double] = [0.2, 0.5, 1, 2, 5, 10, 20, 30, 50, 80, 100, 150, 200, 300, 500, 1000, 2000, 5000]
        for c in candidates where c >= p * 1.1 {
            return c
        }
        return ceil(p / 1000.0) * 1000.0
    }
}
