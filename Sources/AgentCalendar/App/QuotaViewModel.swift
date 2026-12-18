import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers
import AgentCalendarCore

enum TimelineMode: String, CaseIterable {
    case h24 = "24h"
    case d7 = "7d"
}

enum MenuBarHealthTone {
    case emerald
    case amber
    case red

    var nsColor: NSColor {
        switch self {
        case .emerald: return NSColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 1)
        case .amber: return NSColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
        case .red: return NSColor(red: 248/255, green: 113/255, blue: 113/255, alpha: 1)
        }
    }
}

@MainActor
@Observable
final class QuotaViewModel {
    var response: AggregatedQuotasResponse?
    var now: Date = Date()
    var viewMode: TimelineMode = .d7
    var isRefreshing = false
    var connectionState: HubConnectionState = .connecting
    var scrollToNowNonce: Int = 0

    private let streamClient: HubStreamClient
    private let localCollector: CollectorScheduler?
    private var clockTimer: Timer?

    init(config: AppConfig, localCollector: CollectorScheduler?) {
        self.localCollector = localCollector
        self.streamClient = HubStreamClient(hubUrl: config.hubUrl, token: config.hubReportToken)
    }

    func start() {
        streamClient.start(
            onUpdate: { [weak self] newResponse in
                Task { @MainActor in
                    self?.response = newResponse
                }
            },
            onStateChange: { [weak self] newState in
                Task { @MainActor in
                    self?.connectionState = newState
                }
            }
        )

        clockTimer?.invalidate()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
            }
        }
    }

    func stop() {
        clockTimer?.invalidate()
        clockTimer = nil
        streamClient.stop()
    }

    func refreshFromHubIfEmpty() {
        guard accounts.isEmpty else { return }
        Task {
            if let latest = try? await streamClient.fetchLatest(), !latest.accounts.isEmpty {
                self.response = latest
                self.now = Date()
            }
        }
    }

    func manualRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            if let localCollector {
                await localCollector.triggerNow()
            } else {
                await streamClient.triggerRemoteRefresh()
            }
            if let latest = try? await streamClient.fetchLatest() {
                self.response = latest
            }
            self.now = Date()
            self.isRefreshing = false
        }
    }

    func switchMode(_ mode: TimelineMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        scrollToNowNonce &+= 1
    }

    func exportICS() {
        let icsText = ICSExporter.generate(from: response, now: now)
        let panel = NSSavePanel()
        panel.title = "导出 AgentCalendar 配额重置日历"
        panel.nameFieldStringValue = "agentcalendar-resets.ics"
        if let icsType = UTType(filenameExtension: "ics") {
            panel.allowedContentTypes = [icsType]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        panel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            try? icsText.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    var accounts: [AggregatedAccountCard] {
        response?.accounts ?? []
    }

    var topWeeklyBars: [QuotaAggregator.WeeklyUsageBarItem] {
        QuotaAggregator.topWeeklyUsageItems(from: accounts, limit: 3)
    }

    var machines: [MachineRecord] {
        response?.machines ?? []
    }

    var onlineMachineCount: Int {
        machines.filter { !$0.isOffline }.count
    }

    var headerSourceSummary: String {
        let sources = Set(accounts.map(\.source))
        let sourceText: String
        if sources.isEmpty {
            sourceText = "等待采集数据"
        } else if sources == [.mock] {
            sourceText = "来源: Mock 模拟数据"
        } else {
            let names = sources.map { sourceDisplay($0) }.sorted().joined(separator: " + ")
            sourceText = "来源: \(names)"
        }
        if machines.count > 1 {
            return "\(sourceText) · \(onlineMachineCount)/\(machines.count) 台在线"
        }
        return sourceText
    }

    var recommendationSummary: String {
        guard let labels = response?.recommendedLabels, !labels.isEmpty else {
            return "暂无可用"
        }
        return labels.joined(separator: " / ")
    }

    var menuBarHealthTone: MenuBarHealthTone {
        if accounts.contains(where: { $0.status == .error || $0.status == .authExpired }) {
            return .red
        }
        if accounts.contains(where: { $0.isOffline || $0.status == .stale || ($0.windows.map(\.usedPercent).max() ?? 0) >= 75 }) {
            return .amber
        }
        return .emerald
    }

    private func sourceDisplay(_ source: QuotaSource) -> String {
        switch source {
        case .localTokenApi: return "Local API"
        case .cliStatus: return "CLI"
        case .logEstimate: return "Log 估算"
        case .adminApi: return "Admin API"
        case .mock: return "Mock"
        }
    }
}
