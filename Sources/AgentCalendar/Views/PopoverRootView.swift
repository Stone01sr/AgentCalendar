import AppKit
import SwiftUI
import AgentCalendarCore

struct PopoverRootView: View {
    @Bindable var viewModel: QuotaViewModel
    @State private var isHoveringMultiMac = false
    @State private var isHoveringRefresh = false
    @State private var isHoveringQuit = false
    @State private var isHoveringSpendSummary = false
    @State private var isHoveringCancelQuit = false
    @State private var isHoveringConfirmQuit = false
    @State private var showMultiMacPanel = false
    @State private var showQuitConfirmation = false
    @State private var hoverController = HoverBreakdownPanelController()
    @State private var hostWindow: NSWindow?
    @State private var activeHoverKey: String?
    @State private var previewMultiMacCommand: MultiMacCommandKind = .join

    private var maxCardsScrollHeight: CGFloat {
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 860
        let lanesCount = max(1, viewModel.accounts.count)
        let lanesHeight = CGFloat(lanesCount) * 14 + CGFloat(max(0, lanesCount - 1)) * 10
        let chromeAndTimelineHeight: CGFloat = 16 + 30 + 14 + 24 + 10 + 22 + lanesHeight + 14 + 6
        let available = visibleHeight - 48 - chromeAndTimelineHeight
        return min(560, max(360, available))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
                .padding(.bottom, 14)

            TimelineSectionView(
                accounts: viewModel.accounts,
                now: viewModel.now,
                viewMode: $viewModel.viewMode,
                scrollToNowNonce: viewModel.scrollToNowNonce,
                onSwitchMode: { viewModel.switchMode($0) },
                onHoverCycle: { target, anchorY in
                    handleWindowHover(target: target, anchorScreenY: anchorY)
                }
            )

            cardsSection

            hiddenKeyboardShortcuts
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .frame(width: DesignTokens.popoverWidth, alignment: .topLeading)
        .background {
            ZStack {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                DesignTokens.popoverBg
            }
            .ignoresSafeArea()
        }
        .background {
            MenuBarWindowHeightSync(
                syncKey: "\(viewModel.accounts.count)-\(viewModel.viewMode.rawValue)-\(viewModel.isSharingEnabled)",
                onWindowResolved: { win in
                    hostWindow = win
                },
                onWindowDismiss: {
                    activeHoverKey = nil
                    hoverController.hideImmediately()
                }
            )
        }
        .overlay(alignment: .topTrailing) {
            if showQuitConfirmation || showMultiMacPanel {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showQuitConfirmation = false
                                isHoveringCancelQuit = false
                                isHoveringConfirmQuit = false
                                showMultiMacPanel = false
                            }
                        }

                    if showMultiMacPanel {
                        multiMacPopover
                            .padding(.top, 44)
                            .padding(.trailing, 14)
                            .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
                            .zIndex(19)
                    }

                    if showQuitConfirmation {
                        quitConfirmationPopover
                            .padding(.top, 44)
                            .padding(.trailing, 14)
                            .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
                            .zIndex(20)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.setPopoverVisible(true)
            viewModel.refreshFromHubIfEmpty()
        }
        .onDisappear {
            showQuitConfirmation = false
            isHoveringCancelQuit = false
            isHoveringConfirmQuit = false
            showMultiMacPanel = false
            previewMultiMacCommand = .join
            activeHoverKey = nil
            hoverController.hideImmediately()
            viewModel.setPopoverVisible(false)
        }
        .onChange(of: viewModel.response) { _, newResponse in
            guard let activeHoverKey,
                  let currentContent = hoverController.currentContent else {
                return
            }
            switch currentContent {
            case .spendSummary30d:
                if let summary = newResponse?.spendSummary30d, activeHoverKey == "spend-summary-30d" {
                    hoverController.updateIfVisible(with: .spendSummary30d(summary))
                }
            case .cycleBreakdown(let currentTarget):
                guard let accounts = newResponse?.accounts,
                      let matchingAccount = accounts.first(where: { $0.id == currentTarget.accountId }) else {
                    return
                }
                if currentTarget.hoverKey.hasPrefix("window::") {
                    if let matchingWindow = matchingAccount.windows.first(where: { $0.windowType == currentTarget.windowType }) {
                        let updated = HoverBreakdownTarget.fromWindow(
                            accountId: matchingAccount.id,
                            accountLabel: matchingAccount.accountLabel,
                            provider: matchingAccount.provider,
                            window: matchingWindow
                        )
                        if updated.hoverKey == activeHoverKey {
                            hoverController.updateIfVisible(with: .cycleBreakdown(updated))
                        }
                    }
                } else if currentTarget.hoverKey.hasPrefix("cycle::") {
                    let pool = currentTarget.windowType == .h5 ? matchingAccount.cycles5h : matchingAccount.cycles7d
                    if let matchingCycle = pool.first(where: { "cycle::\(matchingAccount.id)::\($0.id)" == currentTarget.hoverKey }) {
                        let updated = HoverBreakdownTarget.fromTimelineCycle(
                            account: matchingAccount,
                            windowType: currentTarget.windowType,
                            cycle: matchingCycle
                        )
                        if updated.hoverKey == activeHoverKey {
                            hoverController.updateIfVisible(with: .cycleBreakdown(updated))
                        }
                    }
                }
            }
        }
    }

    private var multiMacPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.isJoinedCollector {
                joinedCollectorPopoverContent
            } else {
                hostSharingPopoverContent
            }
        }
        .padding(12)
        .frame(width: 288)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hex: 0x1B1E28).opacity(0.97))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
    }

    @ViewBuilder
    private var joinedCollectorPopoverContent: some View {
        HStack {
            Text("已加入多台 Mac 汇总")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.95))

            Spacer()

            Text(joinedConnectionText)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(joinedConnectionColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(joinedConnectionColor.opacity(0.16))
                )
        }

        if let err = viewModel.sharingErrorMessage {
            Text(err)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: 0xFCA5A5))
        }

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("主 Mac")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(viewModel.hubUrl)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 6) {
                Text("本机 ID")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(viewModel.localMachineId)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.28))
        )

        Text("后台采集服务正在向主 Mac 上报额度，当前窗口展示的是主 Mac 的汇总视图。")
            .font(.system(size: 9.5))
            .foregroundStyle(Color.white.opacity(0.62))
            .fixedSize(horizontal: false, vertical: true)

        if !viewModel.machines.isEmpty {
            reportingMachinesSection
        }

        Button {
            viewModel.leaveJoinedHub()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "stop.circle")
                    .font(.system(size: 10, weight: .medium))
                Text(viewModel.isTogglingSharing ? "正在退出..." : "退出汇总（恢复本机模式）")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(Color(hex: 0xFCA5A5))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(hex: 0x7F1D1D).opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color(hex: 0xF87171).opacity(0.35), lineWidth: 0.8)
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isTogglingSharing)
    }

    private var joinedConnectionText: String {
        switch viewModel.connectionState {
        case .connected: return "已连接"
        case .connecting: return "连接中"
        case .disconnected: return "未连接"
        }
    }

    private var joinedConnectionColor: Color {
        switch viewModel.connectionState {
        case .connected: return DesignTokens.emeraldTick
        case .connecting: return Color(hex: 0xFCD34D)
        case .disconnected: return Color(hex: 0xFCA5A5)
        }
    }

    @ViewBuilder
    private var hostSharingPopoverContent: some View {
            HStack {
                Text("多台 Mac 汇总")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))

                Spacer()

                Toggle("", isOn: Binding(
                    get: { viewModel.isSharingEnabled },
                    set: { newValue in viewModel.toggleSharing(newValue) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(viewModel.isTogglingSharing)
            }

            if let err = viewModel.sharingErrorMessage {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: 0xFCA5A5))
            }

            if viewModel.isSharingEnabled {
                if viewModel.detectedAddresses.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(viewModel.detectedAddresses) { addr in
                            let selected = viewModel.selectedAddressIP == addr.ip
                            Button {
                                viewModel.selectedAddressIP = addr.ip
                            } label: {
                                Text("\(addr.label) · \(addr.ip)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.70))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(selected ? Color.white.opacity(0.18) : Color.white.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Text(viewModel.commandText(for: previewMultiMacCommand))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.32))
                    )

                Text("在另一台 Mac 终端粘贴运行即可（悬停按钮可预览对应命令）")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.60))

                HStack(spacing: 6) {
                    multiMacCommandButton(kind: .join, title: "复制加入", icon: "doc.on.doc", isPrimary: true)
                    multiMacCommandButton(kind: .restart, title: "重启采集", icon: "arrow.clockwise")
                    multiMacCommandButton(kind: .unjoin, title: "停止采集", icon: "stop.circle", isDestructive: true)
                }

                reportingMachinesSection
            } else {
                Text("开启后本机将监听 0.0.0.0:\(viewModel.hubPort) 并生成鉴权口令，接收其他 Mac 上报的额度。")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
    }

    private var reportingMachinesSection: some View {
        let statuses = viewModel.reportingMachineStatuses
        let remote = statuses.filter { !$0.isLocal }
        let onlineRemote = remote.filter(\.isOnline).count

        return VStack(alignment: .leading, spacing: 6) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)

            HStack {
                Text("上报中的 Mac")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.90))
                Spacer()
                Text(remote.isEmpty ? "暂无其他 Mac" : "其他 Mac \(onlineRemote)/\(remote.count) 台在线")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(onlineRemote > 0 ? DesignTokens.emeraldTick : Color.white.opacity(0.55))
            }

            if remote.isEmpty {
                Text("在另一台 Mac 运行加入命令后，将在这里显示。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.55))
            }

            ForEach(statuses) { status in
                HStack(spacing: 6) {
                    Circle()
                        .fill(status.isOnline ? DesignTokens.emeraldTick : Color.white.opacity(0.30))
                        .frame(width: 6, height: 6)
                    Text(status.machineId)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(status.isOnline ? 0.90 : 0.55))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if status.isLocal {
                        Text("本机")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.70))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                            )
                    }
                    Spacer(minLength: 4)
                    Text(viewModel.lastSeenText(for: status))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(status.isOnline ? 0.60 : 0.42))
                        .lineLimit(1)
                }
            }
        }
    }

    private func multiMacCommandButton(
        kind: MultiMacCommandKind,
        title: String,
        icon: String,
        isDestructive: Bool = false,
        isPrimary: Bool = false
    ) -> some View {
        let isCopied = viewModel.copiedCommand == kind
        let fgColor: Color = if isCopied {
            Color(hex: 0x09090B)
        } else if isDestructive {
            Color(hex: 0xFCA5A5)
        } else if isPrimary {
            Color.white
        } else {
            Color.white.opacity(0.88)
        }
        let bgColor: Color = if isCopied {
            DesignTokens.emeraldNow
        } else if isDestructive {
            Color(hex: 0xEF4444).opacity(0.18)
        } else if isPrimary {
            Color.white.opacity(0.16)
        } else {
            Color.white.opacity(0.09)
        }

        return Button {
            previewMultiMacCommand = kind
            viewModel.copyMultiMacCommand(kind)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isCopied ? "checkmark" : icon)
                    .font(.system(size: 9, weight: .semibold))
                Text(isCopied ? "已复制" : title)
                    .lineLimit(1)
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(fgColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(bgColor)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                previewMultiMacCommand = kind
            }
        }
    }

    private var quitConfirmationPopover: some View {
        VStack(spacing: 11) {
            Text("确认退出？")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.95))
                .frame(maxWidth: .infinity, alignment: .center)

            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showQuitConfirmation = false
                        isHoveringCancelQuit = false
                        isHoveringConfirmQuit = false
                    }
                } label: {
                    Text("取消")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(isHoveringCancelQuit ? 0.16 : 0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringCancelQuit = hovering
                }

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("确认")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(hex: 0xEF4444).opacity(isHoveringConfirmQuit ? 0.85 : 0.72))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(Color(hex: 0xFCA5A5).opacity(0.28), lineWidth: 0.5)
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringConfirmQuit = hovering
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(width: 156)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.thinMaterial)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DesignTokens.popoverBg)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.38), radius: 14, y: 6)
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                AgentCalendarLogoIcon()
                    .foregroundStyle(Color.white.opacity(0.95))

                Text("AgentCalendar")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
            }

            Spacer()

            HStack(spacing: 8) {
                if case .disconnected = viewModel.connectionState {
                    Circle()
                        .fill(Color(hex: 0xFCA5A5))
                        .frame(width: 5, height: 5)
                        .help("Hub 重连中...")
                }

                if let summary = viewModel.spendSummary30d {
                    HStack(spacing: 4) {
                        Text("30d")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.58))
                        Text(DesignTokens.formatUSD(summary.totalCostUsd))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.92))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHoveringSpendSummary ? Color.white.opacity(0.16) : Color.white.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.white.opacity(isHoveringSpendSummary ? 0.22 : 0.10), lineWidth: 0.5)
                            )
                    )
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        isHoveringSpendSummary = hovering
                        handleSpendSummaryHover(
                            hovering: hovering,
                            summary: summary,
                            anchorScreenY: NSEvent.mouseLocation.y
                        )
                    }
                }

                HStack(spacing: 4) {
                    Button {
                        viewModel.refreshHostAddresses()
                        previewMultiMacCommand = .join
                        withAnimation(.easeOut(duration: 0.14)) {
                            showQuitConfirmation = false
                            showMultiMacPanel.toggle()
                        }
                    } label: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(
                                (viewModel.isSharingEnabled || viewModel.isJoinedCollector)
                                    ? (viewModel.isJoinedCollector ? joinedConnectionColor : DesignTokens.emeraldTick)
                                    : ((isHoveringMultiMac || showMultiMacPanel) ? Color.white : Color.white.opacity(0.65))
                            )
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill((isHoveringMultiMac || showMultiMacPanel) ? Color.white.opacity(0.15) : Color.clear)
                            )
                            .overlay(alignment: .topTrailing) {
                                if viewModel.isSharingEnabled && viewModel.onlineRemoteMachineCount > 0 {
                                    Text("\(viewModel.onlineRemoteMachineCount)")
                                        .font(.system(size: 8, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color.black.opacity(0.85))
                                        .padding(.horizontal, 3)
                                        .frame(minWidth: 11, minHeight: 11)
                                        .background(Capsule().fill(DesignTokens.emeraldTick))
                                        .offset(x: 2, y: -1)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringMultiMac = hovering
                    }
                    .help(
                        viewModel.isJoinedCollector
                            ? "已加入多台 Mac 汇总（\(viewModel.hubUrl)）"
                            : (viewModel.isSharingEnabled
                                ? "多台 Mac 汇总已开启 · \(viewModel.onlineRemoteMachineCount) 台其他 Mac 正在上报（点击查看详情）"
                                : "配置多台 Mac 汇总")
                    )

                    Button {
                        viewModel.manualRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isHoveringRefresh ? Color.white : Color.white.opacity(0.80))
                            .rotationEffect(.degrees(viewModel.isRefreshing ? 360 : 0))
                            .animation(
                                viewModel.isRefreshing
                                    ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                    : .default,
                                value: viewModel.isRefreshing
                            )
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHoveringRefresh ? Color.white.opacity(0.15) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringRefresh = hovering
                    }
                    .disabled(viewModel.isRefreshing)
                    .help("刷新额度 (⌘R · 右键查看更多操作)")

                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showMultiMacPanel = false
                            showQuitConfirmation.toggle()
                        }
                    } label: {
                        Image(systemName: "power")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle((isHoveringQuit || showQuitConfirmation) ? Color(hex: 0xFCA5A5) : Color.white.opacity(0.65))
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill((isHoveringQuit || showQuitConfirmation) ? Color.white.opacity(0.15) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringQuit = hovering
                    }
                    .help("退出 AgentCalendar (⌘Q)")
                }
            }
        }
        .contextMenu {
            Button("刷新额度 (⌘R)") {
                viewModel.manualRefresh()
            }
            Button("导出重置日历 .ics (⌘E)") {
                viewModel.exportICS()
            }
            Divider()
            Button("退出 AgentCalendar (⌘Q)") {
                withAnimation(.easeOut(duration: 0.15)) {
                    showQuitConfirmation = true
                }
            }
        }
    }

    @ViewBuilder
    private var cardsSection: some View {
        if viewModel.accounts.isEmpty {
            VStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("正在采集额度数据...")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DesignTokens.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
        } else if viewModel.accounts.count > 4 {
            let contentWidth = DesignTokens.popoverWidth - 32
            VerticalCardsScrollView(viewportWidth: contentWidth, maxHeight: maxCardsScrollHeight) {
                cardListContent
                    .frame(width: contentWidth, alignment: .leading)
            }
        } else {
            cardListContent
        }
    }

    private var cardListContent: some View {
        VStack(spacing: 0) {
            ForEach(Array(viewModel.accounts.enumerated()), id: \.element.id) { index, account in
                AgentCardView(
                    account: account,
                    now: viewModel.now,
                    onHoverWindow: { target, anchorY in
                        handleWindowHover(target: target, anchorScreenY: anchorY)
                    }
                )
                if index < viewModel.accounts.count - 1 {
                    Rectangle()
                        .fill(DesignTokens.dividerSubtle)
                        .frame(height: 1)
                }
            }
        }
    }

    private func handleWindowHover(target: HoverBreakdownTarget?, anchorScreenY: CGFloat) {
        guard let target else { return }
        if anchorScreenY < 0 {
            if activeHoverKey == target.hoverKey {
                activeHoverKey = nil
                hoverController.scheduleHide(delay: 0.08)
            }
            return
        }
        activeHoverKey = target.hoverKey
        if let parentWindow = hostWindow ?? NSApp.keyWindow {
            hoverController.show(
                content: .cycleBreakdown(target),
                anchorScreenY: anchorScreenY,
                parentWindow: parentWindow
            )
        }
    }

    private func handleSpendSummaryHover(hovering: Bool, summary: SpendSummary30d, anchorScreenY: CGFloat) {
        let key = "spend-summary-30d"
        if !hovering {
            if activeHoverKey == key {
                activeHoverKey = nil
                hoverController.scheduleHide(delay: 0.08)
            }
            return
        }
        activeHoverKey = key
        if let parentWindow = hostWindow ?? NSApp.keyWindow {
            hoverController.show(
                content: .spendSummary30d(summary),
                anchorScreenY: anchorScreenY,
                parentWindow: parentWindow
            )
        }
    }

    private var hiddenKeyboardShortcuts: some View {
        HStack(spacing: 0) {
            Button("") { viewModel.manualRefresh() }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { viewModel.exportICS() }
                .keyboardShortcut("e", modifiers: .command)
            Button("") {
                withAnimation(.easeOut(duration: 0.15)) {
                    showQuitConfirmation = true
                }
            }
                .keyboardShortcut("q", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }
}

// MARK: - AppKit Vertical Cards ScrollView & MenuBar Window Height Sync

private final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

private final class VerticalCardsNSScrollView: NSScrollView {
    var hostingView: NSView?
    var lastMeasuredHeight: CGFloat = 0
    var currentMaxHeight: CGFloat = 500

    override var intrinsicContentSize: NSSize {
        let h = min(currentMaxHeight, max(1, lastMeasuredHeight))
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }

    /// Measures `hostingView.fittingSize.height` WITHOUT calling `layoutSubtreeIfNeeded()`
    /// to avoid AttributeGraph re-entrancy crashes during SwiftUI's `sizeThatFits` pass.
    func updateContentSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        currentMaxHeight = maxHeight
        guard let hosting = hostingView else { return 0 }
        let targetWidth = max(1, width)
        let fitHeight = ceil(hosting.fittingSize.height)
        let clampedHeight = max(1, fitHeight)
        if abs(hosting.frame.height - clampedHeight) > 0.5 || abs(hosting.frame.width - targetWidth) > 0.5 {
            hosting.frame = NSRect(x: 0, y: 0, width: targetWidth, height: clampedHeight)
        }
        lastMeasuredHeight = clampedHeight
        return clampedHeight
    }
}

private struct VerticalCardsScrollView<Content: View>: NSViewRepresentable {
    let viewportWidth: CGFloat
    let maxHeight: CGFloat
    let content: () -> Content

    func makeNSView(context: Context) -> VerticalCardsNSScrollView {
        let scrollView = VerticalCardsNSScrollView()
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none

        let hosting = NSHostingView(rootView: content())
        hosting.translatesAutoresizingMaskIntoConstraints = true
        scrollView.hostingView = hosting
        scrollView.documentView = hosting
        let newHeight = scrollView.updateContentSize(forWidth: viewportWidth, maxHeight: maxHeight)
        scrollView.hasVerticalScroller = newHeight > maxHeight + 1
        return scrollView
    }

    func updateNSView(_ scrollView: VerticalCardsNSScrollView, context: Context) {
        guard let hosting = scrollView.hostingView as? NSHostingView<Content> else { return }
        hosting.rootView = content()
        let oldHeight = scrollView.lastMeasuredHeight
        let oldMax = scrollView.currentMaxHeight
        let newHeight = scrollView.updateContentSize(forWidth: viewportWidth, maxHeight: maxHeight)
        let visibleHeight = min(maxHeight, newHeight)
        scrollView.hasVerticalScroller = newHeight > maxHeight + 1

        let maxScrollY = max(0, newHeight - visibleHeight)
        let currentY = scrollView.contentView.bounds.origin.y
        if currentY > maxScrollY {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        if abs(oldHeight - newHeight) > 0.5 || abs(oldMax - maxHeight) > 0.5 {
            scrollView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VerticalCardsNSScrollView, context: Context) -> CGSize? {
        let width = (proposal.width != nil && proposal.width! > 0) ? proposal.width! : viewportWidth
        let contentHeight = nsView.lastMeasuredHeight > 0
            ? nsView.lastMeasuredHeight
            : nsView.updateContentSize(forWidth: width, maxHeight: maxHeight)
        return CGSize(width: width, height: min(maxHeight, contentHeight))
    }
}

private final class WindowHeightSyncNSView: NSView {
    var lastSyncKey: String = ""
    var onWindowResolved: ((NSWindow) -> Void)?
    var onWindowDismiss: (() -> Void)?
    nonisolated(unsafe) var windowObservers: [NSObjectProtocol] = []

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if newWindow == nil {
            onWindowDismiss?()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // UI palette is dark-only (white text on frosted glass); pin the host
        // window to Dark Aqua so the material stays dark in system Light Mode.
        window.appearance = NSAppearance(named: .darkAqua)
        onWindowResolved?(window)

        let keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleSync()
            }
        }
        let resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onWindowDismiss?()
            }
        }
        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onWindowDismiss?()
            }
        }
        windowObservers = [keyObserver, resignObserver, closeObserver]
        scheduleSync()
    }

    func scheduleSync() {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let window = self.window,
                  let contentView = window.contentView else { return }
            let fit = contentView.fittingSize
            guard fit.width > 10, fit.height > 10 else { return }
            let currentContent = window.contentRect(forFrameRect: window.frame).size
            if abs(currentContent.height - fit.height) > 1.0 || abs(currentContent.width - fit.width) > 1.0 {
                let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: fit)).size
                let oldFrame = window.frame
                let newFrame = NSRect(
                    x: oldFrame.origin.x,
                    y: oldFrame.maxY - targetFrameSize.height,
                    width: targetFrameSize.width,
                    height: targetFrameSize.height
                )
                window.setFrame(newFrame, display: true, animate: false)
            }
        }
    }
}

private struct MenuBarWindowHeightSync: NSViewRepresentable {
    let syncKey: String
    var onWindowResolved: ((NSWindow) -> Void)? = nil
    var onWindowDismiss: (() -> Void)? = nil

    func makeNSView(context: Context) -> WindowHeightSyncNSView {
        let view = WindowHeightSyncNSView(frame: .zero)
        view.lastSyncKey = syncKey
        view.onWindowResolved = onWindowResolved
        view.onWindowDismiss = onWindowDismiss
        return view
    }

    func updateNSView(_ nsView: WindowHeightSyncNSView, context: Context) {
        nsView.onWindowResolved = onWindowResolved
        nsView.onWindowDismiss = onWindowDismiss
        if nsView.lastSyncKey != syncKey {
            nsView.lastSyncKey = syncKey
            nsView.scheduleSync()
        }
    }
}
