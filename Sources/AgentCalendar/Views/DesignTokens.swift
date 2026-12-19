import AppKit
import SwiftUI
import AgentCalendarCore

enum DesignTokens {
    static let popoverWidth: CGFloat = 392
    static let popoverBg = Color(red: 22/255, green: 24/255, blue: 32/255).opacity(0.18)
    static let trackBg = Color.white.opacity(0.12)
    static let timelineLaneBg = Color.white.opacity(0.04)
    static let timelineCycleTrackBg = Color.white.opacity(0.10)
    static let dividerSubtle = Color.white.opacity(0.10)
    static let dividerSection = Color.white.opacity(0.12)

    static let emeraldNow = Color(hex: 0x34D399)
    static let emeraldTick = Color(hex: 0x6EE7B7)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.75)
    static let textMuted = Color.white.opacity(0.55)

    static func dotColor(for provider: Provider) -> Color {
        switch provider {
        case .claude: return Color(hex: 0xF59E0B)
        case .codex: return Color(hex: 0x10B981)
        case .agy: return Color(hex: 0x38BDF8)
        }
    }

    static func palette(for provider: Provider) -> [Color] {
        switch provider {
        case .claude:
            return [Color(hex: 0xFBBF24), Color(hex: 0xF59E0B), Color(hex: 0xD97706), Color(hex: 0xB45309), Color(hex: 0x92400E)]
        case .codex:
            return [Color(hex: 0x34D399), Color(hex: 0x10B981), Color(hex: 0x059669), Color(hex: 0x047857), Color(hex: 0x065F46)]
        case .agy:
            return [Color(hex: 0x38BDF8), Color(hex: 0x0EA5E9), Color(hex: 0x0284C7), Color(hex: 0x0369A1), Color(hex: 0x075985)]
        }
    }

    static func densityColor(for provider: Provider, densityPercent: Double) -> Color {
        if densityPercent <= 0 {
            return Color.white.opacity(0.10)
        }
        let scale = palette(for: provider)
        if densityPercent < 25 { return scale[0] }
        if densityPercent < 50 { return scale[1] }
        if densityPercent < 70 { return scale[2] }
        if densityPercent < 85 { return scale[3] }
        return scale[4]
    }

    static func labelTextColor(densityPercent: Double) -> Color {
        densityPercent >= 50 ? .white : Color(hex: 0x09090B)
    }

    static func badgeTextColor(for tone: BadgeTone) -> Color {
        switch tone {
        case .amber: return Color(hex: 0xFCD34D)
        case .emerald: return Color(hex: 0x6EE7B7)
        case .sky: return Color(hex: 0x7DD3FC)
        case .red: return Color(hex: 0xFCA5A5)
        case .zinc: return Color(hex: 0xA1A1AA)
        }
    }

    static func shortWindowCode(for type: WindowType) -> String {
        switch type {
        case .h5: return "5h"
        case .d7: return "7d"
        case .daily: return "1d"
        case .monthly: return "1m"
        }
    }

    static func formatCountdown(to target: Date?, from now: Date) -> String {
        guard let target else { return "--" }
        let seconds = max(0, Int(target.timeIntervalSince(now)))
        if seconds < 60 {
            return "即将重置"
        }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }

    static func formatChineseNow(_ date: Date) -> String {
        let cal = Calendar.current
        let weekdayIdx = cal.component(.weekday, from: date) - 1
        let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let weekday = (weekdayIdx >= 0 && weekdayIdx < weekdays.count) ? weekdays[weekdayIdx] : ""
        let month = cal.component(.month, from: date)
        let day = cal.component(.day, from: date)
        let hour = cal.component(.hour, from: date)
        let minute = cal.component(.minute, from: date)
        return String(format: "%02d/%02d %@ %02d:%02d", month, day, weekday, hour, minute)
    }

    static func formatHMS(_ date: Date?) -> String {
        guard let date else { return "--:--:--" }
        let cal = Calendar.current
        return String(
            format: "%02d:%02d:%02d",
            cal.component(.hour, from: date),
            cal.component(.minute, from: date),
            cal.component(.second, from: date)
        )
    }

    static func formatUSD(_ amount: Double) -> String {
        let clamped = max(0, amount)
        if clamped >= 100 {
            return String(format: "$%.1f", clamped)
        }
        return String(format: "$%.2f", clamped)
    }

    static func formatTokens(_ count: Int64) -> String {
        let c = max(0, count)
        if c >= 1_000_000_000 {
            return String(format: "%.1fB", Double(c) / 1_000_000_000.0)
        }
        if c >= 1_000_000 {
            return String(format: "%.1fM", Double(c) / 1_000_000.0)
        }
        if c >= 1_000 {
            return String(format: "%.1fK", Double(c) / 1_000.0)
        }
        return "\(c)"
    }

    static func formatShortMonthDay(_ date: Date?) -> String {
        guard let date else { return "--" }
        let cal = Calendar.current
        return "\(cal.component(.month, from: date))/\(cal.component(.day, from: date))"
    }

    static func formatCycleRange(start: Date?, end: Date?, windowType: WindowType) -> String {
        guard let start, let end else { return "" }
        let cal = Calendar.current
        if windowType == .h5 {
            let sh = cal.component(.hour, from: start)
            let sm = cal.component(.minute, from: start)
            let eh = cal.component(.hour, from: end)
            let em = cal.component(.minute, from: end)
            if cal.isDate(start, inSameDayAs: end) {
                return String(format: "%02d:%02d–%02d:%02d", sh, sm, eh, em)
            }
            let emd = "\(cal.component(.month, from: end))/\(cal.component(.day, from: end))"
            return String(format: "%02d:%02d–%@ %02d:%02d", sh, sm, emd, eh, em)
        }
        return "\(formatShortMonthDay(start))–\(formatShortMonthDay(end))"
    }
}

/// Native macOS translucent frosted-glass backdrop matching Shadowrocket / CodexBar popovers.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

/// Staggered timeline bars + NOW line icon matching `design_v2.html`.
struct AgentCalendarLogoIcon: View {
    var body: some View {
        Canvas { context, size in
            let sx = size.width / 24.0
            let sy = size.height / 20.0

            let bars: [CGRect] = [
                CGRect(x: 2 * sx, y: 2 * sy, width: 12 * sx, height: 3.2 * sy),
                CGRect(x: 7 * sx, y: 8.4 * sy, width: 12 * sx, height: 3.2 * sy),
                CGRect(x: 4 * sx, y: 14.8 * sy, width: 12 * sx, height: 3.2 * sy)
            ]

            for rect in bars {
                let path = Path(roundedRect: rect, cornerRadius: 1.6 * min(sx, sy))
                context.stroke(
                    path,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: 2.0 * min(sx, sy), lineCap: .round)
                )
            }

            var line = Path()
            line.move(to: CGPoint(x: 15 * sx, y: 0.8 * sy))
            line.addLine(to: CGPoint(x: 15 * sx, y: 19.2 * sy))
            context.stroke(
                line,
                with: .foreground,
                style: StrokeStyle(lineWidth: 1.6 * min(sx, sy), lineCap: .round)
            )
        }
        .frame(width: 16, height: 14)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, opacity: alpha)
    }
}
