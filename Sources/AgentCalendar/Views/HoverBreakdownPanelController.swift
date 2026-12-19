import AppKit
import SwiftUI
import AgentCalendarCore

enum HoverPanelContent: Equatable {
    case cycleBreakdown(HoverBreakdownTarget)
    case spendSummary30d(SpendSummary30d)

    var hoverKey: String {
        switch self {
        case .cycleBreakdown(let target):
            return target.hoverKey
        case .spendSummary30d:
            return "spend-summary-30d"
        }
    }

    var panelSize: CGSize {
        switch self {
        case .cycleBreakdown:
            return UsageBreakdownPopoverView.panelSize
        case .spendSummary30d(let summary):
            return SpendSummaryPopoverView.panelSize(for: summary)
        }
    }
}

private struct HoverPanelRootView: View {
    let content: HoverPanelContent

    var body: some View {
        switch content {
        case .cycleBreakdown(let target):
            UsageBreakdownPopoverView(target: target)
        case .spendSummary30d(let summary):
            SpendSummaryPopoverView(summary: summary)
        }
    }
}

@MainActor
final class HoverBreakdownPanelController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<HoverPanelRootView>?
    private var hideWorkItem: DispatchWorkItem?
    private(set) var currentContent: HoverPanelContent?

    func show(content: HoverPanelContent, anchorScreenY: CGFloat, parentWindow: NSWindow) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        currentContent = content

        let panelSize = content.panelSize
        let panel = ensurePanel(size: panelSize, initialContent: content)
        hostingView?.rootView = HoverPanelRootView(content: content)
        hostingView?.frame = NSRect(origin: .zero, size: panelSize)
        panel.level = parentWindow.level

        let parentFrame = parentWindow.frame
        let visibleFrame = (parentWindow.screen ?? NSScreen.main)?.visibleFrame

        var x = parentFrame.minX - panelSize.width - 10
        if let visibleFrame, x < visibleFrame.minX + 8 {
            x = parentFrame.maxX + 10
        }

        var y = anchorScreenY - panelSize.height / 2.0
        if let visibleFrame {
            let minY = visibleFrame.minY + 8
            let maxY = visibleFrame.maxY - panelSize.height - 8
            if maxY >= minY {
                y = min(max(y, minY), maxY)
            }
        }

        let targetFrame = NSRect(origin: CGPoint(x: round(x), y: round(y)), size: panelSize)
        let wasVisible = panel.isVisible
        panel.setFrame(targetFrame, display: true)

        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFront(nil)
        }
    }

    func updateIfVisible(with content: HoverPanelContent) {
        guard let panel, panel.isVisible, currentContent?.hoverKey == content.hoverKey else { return }
        currentContent = content
        let newSize = content.panelSize
        hostingView?.rootView = HoverPanelRootView(content: content)
        if abs(panel.frame.size.width - newSize.width) > 0.5 || abs(panel.frame.size.height - newSize.height) > 0.5 {
            var frame = panel.frame
            frame.origin.y += frame.size.height - newSize.height
            frame.size = newSize
            panel.setFrame(frame, display: true)
            hostingView?.frame = NSRect(origin: .zero, size: newSize)
        }
    }

    func scheduleHide(delay: TimeInterval = 0.08) {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.hideImmediately()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        currentContent = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel(size: NSSize, initialContent: HoverPanelContent) -> NSPanel {
        if let existing = panel {
            return existing
        }

        let createdPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        createdPanel.isOpaque = false
        createdPanel.backgroundColor = .clear
        createdPanel.appearance = NSAppearance(named: .darkAqua)
        createdPanel.hasShadow = true
        createdPanel.ignoresMouseEvents = true
        createdPanel.isFloatingPanel = true
        createdPanel.hidesOnDeactivate = false
        createdPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let hosting = NSHostingView(rootView: HoverPanelRootView(content: initialContent))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        createdPanel.contentView = hosting

        self.panel = createdPanel
        self.hostingView = hosting
        return createdPanel
    }
}
