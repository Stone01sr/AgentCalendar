import AppKit
import SwiftUI
import AgentCalendarCore

struct PopoverRootView: View {
    @Bindable var viewModel: QuotaViewModel
    @State private var isHoveringMultiMac = false
    @State private var isHoveringRefresh = false
    @State private var isHoveringQuit = false
    @State private var showMultiMacPanel = false
    @State private var showQuitConfirmation = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                .ignoresSafeArea()
            DesignTokens.popoverBg
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                headerSection
                    .padding(.bottom, 14)

                TimelineSectionView(
                    accounts: viewModel.accounts,
                    now: viewModel.now,
                    viewMode: $viewModel.viewMode,
                    scrollToNowNonce: viewModel.scrollToNowNonce,
                    onSwitchMode: { viewModel.switchMode($0) }
                )

                cardsSection

                hiddenKeyboardShortcuts
            }
            .padding(.top, 16)
            .padding(.horizontal, 16)
            .padding(.bottom, 6)

            if showQuitConfirmation || showMultiMacPanel {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showQuitConfirmation = false
                            showMultiMacPanel = false
                        }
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
        .frame(width: DesignTokens.popoverWidth)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.refreshFromHubIfEmpty()
        }
        .onDisappear {
            showQuitConfirmation = false
            showMultiMacPanel = false
        }
    }

    private var multiMacPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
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

                Text(viewModel.currentJoinCommand)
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

                HStack {
                    Text("在另一台 Mac 终端粘贴运行即可")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(0.60))

                    Spacer()

                    Button {
                        viewModel.copyJoinCommand()
                    } label: {
                        Text(viewModel.copiedJoinCommand ? "✓ 已复制" : "复制加入命令")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(viewModel.copiedJoinCommand ? Color(hex: 0x09090B) : Color.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(viewModel.copiedJoinCommand ? DesignTokens.emeraldNow : Color.white.opacity(0.16))
                            )
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("开启后本机将监听 0.0.0.0:\(viewModel.hubPort) 并生成鉴权口令，接收其他 Mac 上报的额度。")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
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

    private var quitConfirmationPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("确认退出 AgentCalendar？")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.92))

            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showQuitConfirmation = false
                    }
                } label: {
                    Text("取消")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("确认退出")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(hex: 0xEF4444).opacity(0.88))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hex: 0x1B1E28).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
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

                Text(DesignTokens.formatChineseNow(viewModel.now))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.80))
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Button {
                        viewModel.refreshHostAddresses()
                        withAnimation(.easeOut(duration: 0.14)) {
                            showQuitConfirmation = false
                            showMultiMacPanel.toggle()
                        }
                    } label: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(
                                viewModel.isSharingEnabled
                                    ? DesignTokens.emeraldTick
                                    : ((isHoveringMultiMac || showMultiMacPanel) ? Color.white : Color.white.opacity(0.65))
                            )
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill((isHoveringMultiMac || showMultiMacPanel) ? Color.white.opacity(0.15) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringMultiMac = hovering
                    }
                    .help(viewModel.isSharingEnabled ? "多台 Mac 汇总已开启（点击查看加入口令）" : "配置多台 Mac 汇总")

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
            ScrollView(.vertical, showsIndicators: true) {
                cardListContent
            }
            .frame(maxHeight: 360)
        } else {
            cardListContent
        }
    }

    private var cardListContent: some View {
        VStack(spacing: 0) {
            ForEach(Array(viewModel.accounts.enumerated()), id: \.element.id) { index, account in
                AgentCardView(account: account, now: viewModel.now)
                if index < viewModel.accounts.count - 1 {
                    Rectangle()
                        .fill(DesignTokens.dividerSubtle)
                        .frame(height: 1)
                }
            }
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
