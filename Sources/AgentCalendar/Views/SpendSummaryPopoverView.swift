import SwiftUI
import AgentCalendarCore

struct SpendSummaryPopoverView: View {
    let summary: SpendSummary30d

    nonisolated static func panelSize(for summary: SpendSummary30d) -> CGSize {
        let rowCount = max(1, min(6, summary.agents.count))
        let height = min(268, max(152, 114 + CGFloat(rowCount) * 24))
        return CGSize(width: 268, height: height)
    }

    private var dateRangeLabel: String {
        let start = ISO8601Helper.parse(summary.windowStartAt)
        let end = ISO8601Helper.parse(summary.windowEndAt)
        return "\(DesignTokens.formatShortMonthDay(start))–\(DesignTokens.formatShortMonthDay(end))"
    }

    var body: some View {
        let size = Self.panelSize(for: summary)

        VStack(alignment: .leading, spacing: 9) {
            headerSection

            proportionBar

            agentsListSection
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            footerSection
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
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
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("近 30 天用量支出")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DesignTokens.textPrimary)

                Text(dateRangeLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.55))
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Text(DesignTokens.formatUSD(summary.totalCostUsd))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white)

                Text("\(DesignTokens.formatTokens(summary.totalTokens)) tok")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.58))
            }
        }
    }

    private var proportionBar: some View {
        GeometryReader { geo in
            let total = summary.totalCostUsd
            let width = geo.size.width

            HStack(spacing: 1.5) {
                if total <= 0 || summary.agents.isEmpty {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                } else {
                    ForEach(summary.agents) { item in
                        let fraction = item.costUsd / total
                        if fraction > 0.005 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(DesignTokens.dotColor(for: item.provider).opacity(0.90))
                                .frame(width: max(3, (width - CGFloat(max(0, summary.agents.count - 1)) * 1.5) * CGFloat(fraction)))
                        }
                    }
                }
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
    }

    @ViewBuilder
    private var agentsListSection: some View {
        if summary.agents.isEmpty {
            Text("暂无 Agent 用量支出记录")
                .font(.system(size: 10))
                .foregroundStyle(DesignTokens.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            VStack(spacing: 5) {
                ForEach(summary.agents.prefix(6)) { item in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(DesignTokens.dotColor(for: item.provider))
                            .frame(width: 6, height: 6)

                        Text(item.accountLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.90))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text("\(Int(item.sharePercent.rounded()))%")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .fixedSize()

                        Spacer(minLength: 4)

                        Text(DesignTokens.formatUSD(item.costUsd))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .fixedSize()

                        Text(DesignTokens.formatTokens(item.totalTokens))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .frame(width: 38, alignment: .trailing)
                            .lineLimit(1)
                    }
                    .frame(height: 19)
                }
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 6) {
            Text("今日 \(DesignTokens.formatUSD(summary.todayCostUsd))")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(DesignTokens.textSecondary)

            Spacer(minLength: 4)

            Text("按 API 等价单价估算")
                .font(.system(size: 8.5))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}
