import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers
import AgentCalendarCore

enum TimelineMode: String, CaseIterable {
    case h24 = "24h"
    case d7 = "7d"
}

enum MultiMacCommandKind: String, CaseIterable {
    case join
    case restart
    case unjoin
}

struct ReportingMachineStatus: Identifiable, Equatable {
    var id: String { machineId }
    let machineId: String
    let isLocal: Bool
    let isOnline: Bool
    let lastSeenAt: Date?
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

    // Multi-Mac sharing state
    var isSharingEnabled: Bool
    var isJoinedCollector: Bool
    var hubUrl: String
    var isTogglingSharing = false
    var hubPort: UInt16
    var hubReportToken: String?
    var detectedAddresses: [MultiMacManager.DetectedHostAddress] = []
    var selectedAddressIP: String = ""
    var sharingErrorMessage: String?
    var copiedCommand: MultiMacCommandKind? = nil
    var localMachineId: String
    var machineOfflineThreshold: TimeInterval

    private var streamClient: HubStreamClient
    private var localCollector: CollectorScheduler?
    private var clockTimer: Timer?
    private var copyResetTask: Task<Void, Never>?

    init(config: AppConfig, localCollector: CollectorScheduler?) {
        self.localCollector = localCollector
        self.streamClient = HubStreamClient(hubUrl: config.hubUrl, token: config.hubReportToken)
        self.isSharingEnabled = config.isMultiMacSharingEnabled
        self.isJoinedCollector = config.role == .collector
        self.hubUrl = config.hubUrl
        self.hubPort = config.hubPort
        self.hubReportToken = config.hubReportToken
        self.localMachineId = config.machineId
        self.machineOfflineThreshold = config.offlineThresholdSeconds
        refreshHostAddresses()
    }

    func start() {
        streamClient.start(
            onUpdate: { [weak self] newResponse in
                Task { @MainActor in
                    self?.response = newResponse
                    self?.now = Date()
                }
            },
            onStateChange: { [weak self] newState in
                Task { @MainActor in
                    self?.connectionState = newState
                }
            }
        )
    }

    func stop() {
        clockTimer?.invalidate()
        clockTimer = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        copiedCommand = nil
        streamClient.stop()
    }

    func setPopoverVisible(_ visible: Bool) {
        clockTimer?.invalidate()
        clockTimer = nil
        guard visible else { return }

        now = Date()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
            }
        }
    }

    func reconfigure(config: AppConfig, localCollector: CollectorScheduler?) {
        streamClient.stop()
        self.localCollector = localCollector
        self.streamClient = HubStreamClient(hubUrl: config.hubUrl, token: config.hubReportToken)
        self.isSharingEnabled = config.isMultiMacSharingEnabled
        self.isJoinedCollector = config.role == .collector
        self.hubUrl = config.hubUrl
        self.hubPort = config.hubPort
        self.hubReportToken = config.hubReportToken
        self.localMachineId = config.machineId
        self.machineOfflineThreshold = config.offlineThresholdSeconds
        refreshHostAddresses()

        streamClient.start(
            onUpdate: { [weak self] newResponse in
                Task { @MainActor in
                    self?.response = newResponse
                    self?.now = Date()
                }
            },
            onStateChange: { [weak self] newState in
                Task { @MainActor in
                    self?.connectionState = newState
                }
            }
        )
    }

    func refreshHostAddresses() {
        let addresses = MultiMacManager.detectLocalHostAddresses()
        detectedAddresses = addresses
        if selectedAddressIP.isEmpty || !addresses.contains(where: { $0.ip == selectedAddressIP }) {
            selectedAddressIP = addresses.first?.ip ?? "127.0.0.1"
        }
    }

    var currentJoinCommand: String {
        let hostIP = selectedAddressIP.isEmpty ? (detectedAddresses.first?.ip ?? "127.0.0.1") : selectedAddressIP
        let token = hubReportToken ?? ""
        return MultiMacManager.buildJoinCommand(hostIP: hostIP, port: hubPort, token: token)
    }

    var currentRestartCommand: String {
        MultiMacManager.buildRestartCommand()
    }

    var currentUnjoinCommand: String {
        MultiMacManager.buildUnjoinCommand()
    }

    func commandText(for kind: MultiMacCommandKind) -> String {
        switch kind {
        case .join: return currentJoinCommand
        case .restart: return currentRestartCommand
        case .unjoin: return currentUnjoinCommand
        }
    }

    func toggleSharing(_ enabled: Bool) {
        guard !isTogglingSharing else { return }
        isTogglingSharing = true
        sharingErrorMessage = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        copiedCommand = nil
        Task {
            do {
                _ = try await AppRuntimeBootstrap.shared.setHubSharing(enabled: enabled)
                self.refreshHostAddresses()
            } catch {
                self.sharingErrorMessage = error.localizedDescription
            }
            self.isTogglingSharing = false
        }
    }

    func leaveJoinedHub() {
        guard !isTogglingSharing else { return }
        isTogglingSharing = true
        sharingErrorMessage = nil
        Task {
            do {
                _ = try await AppRuntimeBootstrap.shared.leaveJoinedHub()
                self.refreshHostAddresses()
            } catch {
                self.sharingErrorMessage = error.localizedDescription
            }
            self.isTogglingSharing = false
        }
    }

    func copyMultiMacCommand(_ kind: MultiMacCommandKind) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(commandText(for: kind), forType: .string)
        copiedCommand = kind
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if self.copiedCommand == kind {
                self.copiedCommand = nil
            }
        }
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

    var spendSummary30d: SpendSummary30d? {
        response?.spendSummary30d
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

    /// Machines that have reported to this hub, local first, then online, then most recent report.
    /// Online state is re-evaluated against the local clock so a silent Mac turns offline even
    /// when no new SSE push arrives.
    var reportingMachineStatuses: [ReportingMachineStatus] {
        machines.map { record in
            let lastSeen = ISO8601Helper.parse(record.lastSeenAt)
            let staleByClock = lastSeen.map { now.timeIntervalSince($0) > machineOfflineThreshold } ?? true
            return ReportingMachineStatus(
                machineId: record.machineId,
                isLocal: record.machineId == localMachineId,
                isOnline: !record.isOffline && !staleByClock,
                lastSeenAt: lastSeen
            )
        }
        .sorted { lhs, rhs in
            if lhs.isLocal != rhs.isLocal { return lhs.isLocal }
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline }
            return (lhs.lastSeenAt ?? .distantPast) > (rhs.lastSeenAt ?? .distantPast)
        }
    }

    /// Number of *other* Macs currently reporting to this hub.
    var onlineRemoteMachineCount: Int {
        reportingMachineStatuses.filter { !$0.isLocal && $0.isOnline }.count
    }

    func lastSeenText(for status: ReportingMachineStatus) -> String {
        guard let lastSeen = status.lastSeenAt else { return "从未上报" }
        let seconds = max(0, now.timeIntervalSince(lastSeen))
        let ago: String
        if seconds < 60 {
            ago = "刚刚"
        } else if seconds < 3600 {
            ago = "\(Int(seconds / 60)) 分钟前"
        } else if seconds < 86_400 {
            ago = "\(Int(seconds / 3600)) 小时前"
        } else {
            ago = "\(Int(seconds / 86_400)) 天前"
        }
        return status.isOnline ? "\(ago)上报" : "离线 · \(ago)"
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
