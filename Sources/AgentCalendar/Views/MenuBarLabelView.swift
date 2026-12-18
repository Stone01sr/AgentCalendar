import AppKit
import SwiftUI
import AgentCalendarCore

struct MenuBarLabelView: View {
    private let viewModel: QuotaViewModel?
    private let staticItems: [QuotaAggregator.WeeklyUsageBarItem]

    init(viewModel: QuotaViewModel) {
        self.viewModel = viewModel
        self.staticItems = []
    }

    init(items: [QuotaAggregator.WeeklyUsageBarItem] = []) {
        self.viewModel = nil
        self.staticItems = items
    }

    private var activeItems: [QuotaAggregator.WeeklyUsageBarItem] {
        viewModel?.topWeeklyBars ?? staticItems
    }

    private var accessibilitySummary: String {
        let items = activeItems
        guard !items.isEmpty else { return "AgentCalendar" }
        let details = items.map { "\($0.shortLabel) \(Int($0.usedPercent.rounded()))%" }.joined(separator: ", ")
        return "AgentCalendar: \(details)"
    }

    var body: some View {
        let items = activeItems
        Image(nsImage: Self.renderProgressBarsIcon(items: items))
            .accessibilityLabel(accessibilitySummary)
    }

    private static func renderProgressBarsIcon(items: [QuotaAggregator.WeeklyUsageBarItem]) -> NSImage {
        let size = NSSize(width: 22, height: 16)
        let image = NSImage(size: size, flipped: true) { _ in
            // 3 staggered horizontal capsule bars (equal width 15.5pt for fair visual comparison).
            let barRects: [NSRect] = [
                NSRect(x: 1.0, y: 1.2, width: 15.5, height: 3.6),
                NSRect(x: 5.5, y: 6.2, width: 15.5, height: 3.6),
                NSRect(x: 3.0, y: 11.2, width: 15.5, height: 3.6)
            ]

            for (index, rect) in barRects.enumerated() {
                let fraction = index < items.count ? items[index].fillFraction : 0.0
                let radius = rect.height / 2.0
                let capsule = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

                NSGraphicsContext.saveGraphicsState()
                capsule.addClip()

                // Subtle translucent track fill
                NSColor.black.withAlphaComponent(0.14).setFill()
                NSBezierPath(rect: rect).fill()

                // Solid weekly usage fill from left edge
                if fraction > 0 {
                    let fillWidth = max(2.2, rect.width * fraction)
                    let fillRect = NSRect(x: rect.minX, y: rect.minY, width: fillWidth, height: rect.height)
                    NSColor.black.withAlphaComponent(1.0).setFill()
                    NSBezierPath(rect: fillRect).fill()
                }
                NSGraphicsContext.restoreGraphicsState()

                // Crisp capsule outline
                capsule.lineWidth = 1.0
                NSColor.black.withAlphaComponent(0.88).setStroke()
                capsule.stroke()
            }

            // Signature thin vertical NOW line across the staggered timeline bars
            let nowLine = NSBezierPath()
            nowLine.move(to: NSPoint(x: 14.0, y: 0.6))
            nowLine.line(to: NSPoint(x: 14.0, y: 15.4))
            nowLine.lineWidth = 1.0
            nowLine.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.75).setStroke()
            nowLine.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }
}
