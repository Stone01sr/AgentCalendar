import AppKit
import SwiftUI
import AgentCalendarCore

struct PopoverRootView: View {
    @Bindable var viewModel: QuotaViewModel
    @State private var isHoveringRefresh = false

    var body: some View {
        ZStack {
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
        }
        .frame(width: DesignTokens.popoverWidth)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.refreshFromHubIfEmpty()
        }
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
                NSApp.terminate(nil)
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
            Button("") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }
}
