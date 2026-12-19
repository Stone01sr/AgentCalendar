import SwiftUI
import AgentCalendarCore

struct AgentCardView: View {
    let account: AggregatedAccountCard
    let now: Date
    var onHoverWindow: ((HoverBreakdownTarget?, CGFloat) -> Void)? = nil

    var body: some View {
        let badgeColor = DesignTokens.badgeTextColor(for: account.badgeTone)

        VStack(alignment: .leading, spacing: 8) {
            // Flat minimalist row header
            HStack(spacing: 8) {
                Circle()
                    .fill(DesignTokens.dotColor(for: account.provider))
                    .frame(width: 6, height: 6)

                Text(account.accountLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help("\(account.accountLabel) · 节点: \(account.primaryMachineId) · ID: \(account.accountId)")

                Text(account.badgeText)
                    .font(.system(size: 10))
                    .foregroundStyle(badgeColor)
                    .fixedSize()

                if account.reportingMachines.count > 1 {
                    Text("\(account.onlineMachines.count)/\(account.reportingMachines.count)机")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(DesignTokens.textMuted)
                        .fixedSize()
                        .help("共享池上报节点: \(account.reportingMachines.joined(separator: ", "))")
                }

                Spacer(minLength: 4)

                Text(DesignTokens.formatHMS(account.fetchedDate))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(DesignTokens.textMuted)
                    .fixedSize()
            }

            if account.isOffline {
                Text("节点离线（>5m 未上报，保留最后快照: \(account.primaryMachineId)）")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .padding(.leading, 14)
            } else if let errorMessage = account.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 9.5))
                    .foregroundStyle(account.status == .stale ? Color(hex: 0xFCD34D) : Color(hex: 0xFCA5A5))
                    .lineLimit(2)
                    .padding(.leading, 14)
            }

            if account.windows.isEmpty {
                Text("暂无窗口额度数据")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DesignTokens.textMuted)
                    .padding(.leading, 14)
            } else {
                VStack(spacing: 4) {
                    ForEach(account.windows) { window in
                        WindowProgressRow(
                            accountId: account.id,
                            accountLabel: account.accountLabel,
                            provider: account.provider,
                            window: window,
                            now: now,
                            onHoverWindow: onHoverWindow
                        )
                    }
                }
                .padding(.leading, 14)
            }
        }
        .padding(.vertical, 12)
        .opacity(account.isOffline ? 0.68 : 1.0)
    }
}

private struct WindowProgressRow: View {
    let accountId: String
    let accountLabel: String
    let provider: Provider
    let window: AggregatedWindow
    let now: Date
    var onHoverWindow: ((HoverBreakdownTarget?, CGFloat) -> Void)? = nil

    @State private var isHoveringPace = false
    @State private var isHoveringRow = false

    private var supportsBreakdown: Bool {
        window.windowType.supportsBreakdownSlices
    }

    var body: some View {
        let usedPct = min(100, max(0, window.usedPercent))
        let pacePct = min(100, max(0, window.pacePercent))
        let fillColor = DesignTokens.densityColor(for: provider, densityPercent: window.densityPercent)
        let countdownText = window.resetDate != nil
            ? DesignTokens.formatCountdown(to: window.resetDate, from: now)
            : "未激活"

        HStack(spacing: 10) {
            Text(DesignTokens.shortWindowCode(for: window.windowType))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.70))
                .frame(width: 18, alignment: .leading)

            GeometryReader { geo in
                let width = geo.size.width
                let fillWidth = width * CGFloat(usedPct / 100.0)
                let paceX = width * CGFloat(pacePct / 100.0)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DesignTokens.trackBg)
                        .frame(height: 6)

                    if usedPct > 0 {
                        Capsule()
                            .fill(fillColor)
                            .frame(width: max(4, fillWidth), height: 6)
                    }

                    if window.resetDate != nil {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white)
                            .frame(width: 1.5, height: 10)
                            .frame(width: 10, height: 16)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                isHoveringPace = hovering
                            }
                            .overlay(alignment: .top) {
                                if isHoveringPace {
                                    Text("平稳平均基准点 \(Int(pacePct.rounded()))%")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(Color(hex: 0xF4F4F5))
                                        .fixedSize()
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(Color(hex: 0x18181B).opacity(0.92))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .stroke(Color.white.opacity(0.20), lineWidth: 1)
                                                )
                                        )
                                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                                        .offset(y: -26)
                                        .allowsHitTesting(false)
                                }
                            }
                            .position(x: min(max(5, paceX), max(5, width - 5)), y: 3)
                    }
                }
            }
            .frame(height: 6)

            HStack(spacing: 3) {
                Text("\(Int(usedPct.rounded()))%")
                    .foregroundStyle(Color.white)
                Text("·")
                    .foregroundStyle(DesignTokens.textMuted)
                Text(countdownText)
                    .foregroundStyle(DesignTokens.textSecondary)
            }
            .font(.system(size: 9.5, design: .monospaced))
            .frame(width: 82, alignment: .trailing)
            .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHoveringRow && supportsBreakdown ? Color.white.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            guard supportsBreakdown else { return }
            isHoveringRow = hovering
            let target = HoverBreakdownTarget.fromWindow(
                accountId: accountId,
                accountLabel: accountLabel,
                provider: provider,
                window: window
            )
            onHoverWindow?(target, hovering ? NSEvent.mouseLocation.y : -1)
        }
    }
}
