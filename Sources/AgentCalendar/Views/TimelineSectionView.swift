import AppKit
import SwiftUI
import AgentCalendarCore

struct TimelineSectionView: View {
    let accounts: [AggregatedAccountCard]
    let now: Date
    @Binding var viewMode: TimelineMode
    let scrollToNowNonce: Int
    let onSwitchMode: (TimelineMode) -> Void
    var onHoverCycle: ((HoverBreakdownTarget?, CGFloat) -> Void)? = nil

    @State private var scrollOffsetX: CGFloat = 0
    @State private var viewportWidth: CGFloat = 300
    @State private var scrollRequestCounter: Int = 0
    @State private var smoothScrollRequest: Bool = false

    private let pxPerUnit: CGFloat = 25
    private let totalUnits: Double = 40
    private let laneHeight: CGFloat = 14
    private let laneSpacing: CGFloat = 10

    private var trackWidth: CGFloat {
        CGFloat(totalUnits) * pxPerUnit
    }

    private var windowStartDate: Date {
        let cal = Calendar.current
        if viewMode == .h24 {
            let hourStart = cal.dateInterval(of: .hour, for: now)?.start ?? now
            return hourStart.addingTimeInterval(-30 * 3600)
        } else {
            let dayStart = cal.startOfDay(for: now)
            return dayStart.addingTimeInterval(-28 * 86400)
        }
    }

    private var unitDuration: TimeInterval {
        viewMode == .h24 ? 3600 : 86400
    }

    private var nowPosUnits: Double {
        let delta = now.timeIntervalSince(windowStartDate) / unitDuration
        return min(totalUnits, max(0, delta))
    }

    private var nowX: CGFloat {
        CGFloat(nowPosUnits) * pxPerUnit
    }

    private var backToNowButtonTitle: String? {
        if viewportWidth <= 0 { return nil }
        if nowX < scrollOffsetX + 18 {
            return "← 回到当前"
        }
        if nowX > scrollOffsetX + viewportWidth - 18 {
            return "回到当前 →"
        }
        return nil
    }

    private var lanesStackHeight: CGFloat {
        let count = max(1, accounts.count)
        return CGFloat(count) * laneHeight + CGFloat(max(0, count - 1)) * laneSpacing
    }

    var body: some View {
        VStack(spacing: 10) {
            // Top bar: 24h / 7d switch + conditional back-to-now button
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(TimelineMode.allCases, id: \.self) { mode in
                        Button {
                            onSwitchMode(mode)
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(viewMode == mode ? Color.white : Color.white.opacity(0.70))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(viewMode == mode ? Color.white.opacity(0.20) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                )

                Spacer(minLength: 4)

                if let btnTitle = backToNowButtonTitle {
                    Button {
                        smoothScrollRequest = true
                        scrollRequestCounter &+= 1
                    } label: {
                        Text(btnTitle)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0xA7F3D0))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(DesignTokens.emeraldNow.opacity(0.20))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("平滑滚动回到当前时间线")
                }

                Text(DesignTokens.formatChineseNow(now))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
                    .fixedSize()
            }

            // Timeline rows: fixed left labels + horizontally draggable track directly on glass
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: laneSpacing) {
                    ForEach(accounts) { account in
                        Text(account.shortLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.80))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(height: laneHeight, alignment: .leading)
                            .help(account.accountLabel)
                    }
                }
                .frame(width: 68, alignment: .leading)
                .padding(.top, 18)

                HorizontalTimelineScrollView(
                    contentWidth: trackWidth,
                    contentHeight: 18 + lanesStackHeight,
                    targetScrollX: max(0, nowX - max(200, viewportWidth) * 0.65),
                    scrollRequestCounter: scrollRequestCounter,
                    smoothScroll: smoothScrollRequest,
                    onViewportChange: { offsetX, width in
                        self.scrollOffsetX = offsetX
                        self.viewportWidth = width
                    }
                ) {
                    timelineTrackContent
                }
                .frame(height: 22 + lanesStackHeight)
            }
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DesignTokens.dividerSection)
                .frame(height: 1)
        }
        .onAppear {
            smoothScrollRequest = false
            scrollRequestCounter &+= 1
        }
        .onChange(of: scrollToNowNonce) { _, _ in
            smoothScrollRequest = false
            scrollRequestCounter &+= 1
        }
    }

    @ViewBuilder
    private var timelineTrackContent: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 4) {
                ticksHeader
                    .frame(width: trackWidth, height: 14)

                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: laneSpacing) {
                        ForEach(accounts) { account in
                            laneRow(for: account)
                        }
                    }

                    // Precise emerald NOW indicator line
                    VStack(spacing: 0) {
                        Circle()
                            .fill(DesignTokens.emeraldNow)
                            .frame(width: 6, height: 6)
                        Rectangle()
                            .fill(DesignTokens.emeraldNow)
                            .frame(width: 1.5)
                    }
                    .frame(height: lanesStackHeight + 2)
                    .offset(x: nowX - 3, y: -2)
                    .allowsHitTesting(false)
                }
                .frame(width: trackWidth)
            }
        }
        .frame(width: trackWidth, alignment: .topLeading)
    }

    @ViewBuilder
    private var ticksHeader: some View {
        ZStack(alignment: .leading) {
            let ticks = buildTicks()
            ForEach(ticks) { tick in
                Text(tick.label)
                    .font(.system(size: 9, weight: tick.isNow ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(tick.isNow ? DesignTokens.emeraldTick : Color.white.opacity(0.60))
                    .fixedSize()
                    .position(x: tick.x, y: 7)
            }
        }
    }

    private struct TickMark: Identifiable {
        let id: Int
        let label: String
        let x: CGFloat
        let isNow: Bool
    }

    private func buildTicks() -> [TickMark] {
        let cal = Calendar.current
        var result: [TickMark] = []
        if viewMode == .h24 {
            for i in stride(from: 0, through: 40, by: 2) {
                let d = windowStartDate.addingTimeInterval(Double(i) * 3600)
                let h = cal.component(.hour, from: d)
                result.append(TickMark(
                    id: i,
                    label: String(format: "%02d:00", h),
                    x: CGFloat(i) * pxPerUnit,
                    isNow: i == 30
                ))
            }
        } else {
            for i in 0..<40 {
                let d = windowStartDate.addingTimeInterval(Double(i) * 86400)
                let day = cal.component(.day, from: d)
                result.append(TickMark(
                    id: i,
                    label: "\(day)",
                    x: (CGFloat(i) + 0.5) * pxPerUnit,
                    isNow: i == 28
                ))
            }
        }
        return result
    }

    @ViewBuilder
    private func laneRow(for account: AggregatedAccountCard) -> some View {
        let cycles = viewMode == .h24 ? account.cycles5h : account.cycles7d
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(DesignTokens.timelineLaneBg)
                .frame(width: trackWidth, height: laneHeight)

            ForEach(cycles) { cycle in
                if let startDate = cycle.startDate, let endDate = cycle.endDate {
                    let startUnit = startDate.timeIntervalSince(windowStartDate) / unitDuration
                    let endUnit = endDate.timeIntervalSince(windowStartDate) / unitDuration
                    if endUnit > 0 && startUnit < totalUnits {
                        let clampedStart = max(0, startUnit)
                        let clampedEnd = min(totalUnits, endUnit)
                        let cycleWidth = max(6, CGFloat(clampedEnd - clampedStart) * pxPerUnit - 2)
                        let offsetX = CGFloat(clampedStart) * pxPerUnit
                        cycleBar(account: account, cycle: cycle, width: cycleWidth)
                            .offset(x: offsetX)
                    }
                }
            }
        }
        .frame(width: trackWidth, height: laneHeight, alignment: .leading)
    }

    @ViewBuilder
    private func cycleBar(account: AggregatedAccountCard, cycle: TimelineCycle, width: CGFloat) -> some View {
        let windowType: WindowType = viewMode == .h24 ? .h5 : .d7
        let isFutureOnly = cycle.usedPercent <= 0 && (cycle.startDate ?? .distantPast) > now
        TimelineCycleBarView(
            account: account,
            windowType: windowType,
            cycle: cycle,
            width: width,
            laneHeight: laneHeight,
            isInteractive: !isFutureOnly,
            onHoverCycle: onHoverCycle
        )
    }
}

private struct TimelineCycleBarView: View {
    let account: AggregatedAccountCard
    let windowType: WindowType
    let cycle: TimelineCycle
    let width: CGFloat
    let laneHeight: CGFloat
    let isInteractive: Bool
    var onHoverCycle: ((HoverBreakdownTarget?, CGFloat) -> Void)?

    @State private var isHovering = false

    var body: some View {
        let usedPct = min(100, max(0, cycle.usedPercent))
        let fillWidth = width * CGFloat(usedPct / 100.0)
        let fillColor = DesignTokens.densityColor(for: account.provider, densityPercent: cycle.densityPercent)
        let insideTail = usedPct >= 18
        let labelStr = "\(Int(usedPct.rounded()))%"

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(DesignTokens.timelineCycleTrackBg)
                .frame(width: width, height: laneHeight)

            if usedPct > 0 {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(fillColor)
                    .frame(width: max(4, fillWidth), height: laneHeight)
                    .overlay(alignment: .trailing) {
                        if insideTail && fillWidth >= 22 {
                            Text(labelStr)
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DesignTokens.labelTextColor(densityPercent: cycle.densityPercent))
                                .padding(.trailing, 4)
                        }
                    }

                if !insideTail || fillWidth < 22 {
                    Text(labelStr)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0xF4F4F5))
                        .fixedSize()
                        .offset(x: max(4, fillWidth) + 3)
                }
            }
        }
        .frame(width: width, height: laneHeight, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            if isHovering && isInteractive {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.white.opacity(0.45), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            guard isInteractive else { return }
            isHovering = hovering
            let target = HoverBreakdownTarget.fromTimelineCycle(
                account: account,
                windowType: windowType,
                cycle: cycle
            )
            onHoverCycle?(target, hovering ? NSEvent.mouseLocation.y : -1)
        }
    }
}

// MARK: - Drag-scrollable NSScrollView Wrapper

private struct HorizontalTimelineScrollView<Content: View>: NSViewRepresentable {
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    let targetScrollX: CGFloat
    let scrollRequestCounter: Int
    let smoothScroll: Bool
    let onViewportChange: (CGFloat, CGFloat) -> Void
    let content: () -> Content

    func makeCoordinator() -> TimelineScrollCoordinator {
        TimelineScrollCoordinator(onViewportChange: onViewportChange)
    }

    func makeNSView(context: Context) -> DraggableHorizontalScrollView {
        let scrollView = DraggableHorizontalScrollView()
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none

        let hosting = NSHostingView(rootView: content())
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
        scrollView.documentView = hosting
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.scrollView = scrollView
        context.coordinator.observeBoundsChanges()

        return scrollView
    }

    func updateNSView(_ scrollView: DraggableHorizontalScrollView, context: Context) {
        context.coordinator.onViewportChange = onViewportChange

        if let hosting = scrollView.documentView as? NSHostingView<Content> {
            hosting.rootView = content()
            let newFrame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
            if hosting.frame.size != newFrame.size {
                hosting.frame = newFrame
            }
        }

        if context.coordinator.lastScrollRequest != scrollRequestCounter {
            context.coordinator.lastScrollRequest = scrollRequestCounter
            let maxOffset = max(0, contentWidth - scrollView.contentView.bounds.width)
            let clamped = min(maxOffset, max(0, targetScrollX))
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                if smoothScroll {
                    NSAnimationContext.runAnimationGroup { anim in
                        anim.duration = 0.28
                        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: clamped, y: 0))
                    }
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                } else {
                    scrollView.contentView.scroll(to: NSPoint(x: clamped, y: 0))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
                coordinator.notifyViewport()
            }
        }
    }
}

@MainActor
private final class TimelineScrollCoordinator: NSObject {
    weak var scrollView: NSScrollView?
    var onViewportChange: (CGFloat, CGFloat) -> Void
    var lastScrollRequest: Int = -1

    init(onViewportChange: @escaping (CGFloat, CGFloat) -> Void) {
        self.onViewportChange = onViewportChange
    }

    func observeBoundsChanges() {
        guard let clipView = scrollView?.contentView else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
    }

    @objc private func handleBoundsDidChange(_ notification: Notification) {
        notifyViewport()
    }

    func notifyViewport() {
        guard let clipView = scrollView?.contentView else { return }
        onViewportChange(clipView.bounds.origin.x, clipView.bounds.width)
    }
}

private final class DraggableHorizontalScrollView: NSScrollView {
    private var dragStartX: CGFloat = 0
    private var dragStartScrollX: CGFloat = 0
    private var isDragging = false

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        dragStartX = event.locationInWindow.x
        dragStartScrollX = contentView.bounds.origin.x
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let dx = event.locationInWindow.x - dragStartX
        let maxOffset = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
        let target = min(maxOffset, max(0, dragStartScrollX - dx))
        contentView.scroll(to: NSPoint(x: target, y: 0))
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            NSCursor.pop()
        }
    }
}
