import AppKit
import SwiftUI

struct MenuBarLabelView: View {
    var body: some View {
        Image(nsImage: Self.renderTemplateIcon())
            .accessibilityLabel("AgentCalendar")
    }

    private static func renderTemplateIcon() -> NSImage {
        let size = NSSize(width: 19, height: 16)
        let image = NSImage(size: size, flipped: true) { bounds in
            let sx = bounds.width / 24.0
            let sy = bounds.height / 20.0
            let scale = min(sx, sy)

            NSColor.labelColor.setStroke()

            let bars: [NSRect] = [
                NSRect(x: 2 * sx, y: 2 * sy, width: 12 * sx, height: 3.2 * sy),
                NSRect(x: 7 * sx, y: 8.4 * sy, width: 12 * sx, height: 3.2 * sy),
                NSRect(x: 4 * sx, y: 14.8 * sy, width: 12 * sx, height: 3.2 * sy)
            ]

            for rect in bars {
                let path = NSBezierPath(roundedRect: rect, xRadius: 1.6 * scale, yRadius: 1.6 * scale)
                path.lineWidth = 2.0 * scale
                path.lineCapStyle = .round
                path.stroke()
            }

            let nowLine = NSBezierPath()
            nowLine.move(to: NSPoint(x: 15 * sx, y: 0.8 * sy))
            nowLine.line(to: NSPoint(x: 15 * sx, y: 19.2 * sy))
            nowLine.lineWidth = 1.6 * scale
            nowLine.lineCapStyle = .round
            nowLine.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }
}
