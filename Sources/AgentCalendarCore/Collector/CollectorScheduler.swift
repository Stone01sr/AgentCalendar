import Foundation

/// Runs registered `QuotaAdapter`s on a schedule with per-adapter fault isolation,
/// posting sanitized `QuotaReport` payloads to the configured Hub.
public final class CollectorScheduler: @unchecked Sendable {
    private let config: AppConfig
    private let adapters: [any QuotaAdapter]
    private let reporter: QuotaReporterClient
    private let lock = NSLock()
    private var loopTask: Task<Void, Never>?
    private var isCollecting = false
    private var isStarted = false
    private var isPausedState = false

    public var isPaused: Bool {
        lock.withLock { isPausedState }
    }

    public var isRunningLoop: Bool {
        lock.withLock { loopTask != nil }
    }

    public init(config: AppConfig, adapters: [any QuotaAdapter]? = nil) {
        self.config = config
        self.adapters = adapters ?? Self.makeAdapters(for: config.enabledAdapters)
        self.reporter = QuotaReporterClient(hubUrl: config.hubUrl, token: config.hubReportToken)
    }

    public static func makeAdapters(for names: [String]) -> [any QuotaAdapter] {
        var result: [any QuotaAdapter] = []
        var seen: Set<String> = []
        for raw in names {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            switch key {
            case "mock":
                result.append(MockAdapter())
            case "claude":
                result.append(ClaudeAdapter())
            case "codex":
                result.append(CodexAdapter())
            case "agy":
                result.append(AgyAdapter())
            default:
                fputs("[Collector] Unknown adapter '\(key)', skipping.\n", stderr)
            }
        }
        if result.isEmpty {
            result.append(MockAdapter())
        }
        return result
    }

    /// Seeds initial historical snapshots into a local store when MockAdapter is enabled
    /// and the database currently has zero snapshots.
    public func seedMockHistoryIfNeeded(into store: SQLiteQuotaStore, now: Date = Date()) {
        guard let mock = adapters.compactMap({ $0 as? MockAdapter }).first else { return }
        do {
            let count = try store.snapshotCount()
            if count == 0 {
                let seeds = mock.generateHistoricalSeedReports(machineId: config.machineId, now: now)
                try store.ingest(reports: seeds, receivedAt: now, updateMachineLastSeen: true)
            }
        } catch {
            fputs("[Collector] Failed to seed mock history: \(error.localizedDescription)\n", stderr)
        }
    }

    public func start() {
        lock.withLock {
            isStarted = true
            guard !isPausedState, loopTask == nil else { return }
            spawnLoopTaskUnlocked(triggerImmediately: true)
        }
    }

    public func stop() {
        let task = lock.withLock {
            isStarted = false
            isPausedState = false
            let current = loopTask
            loopTask = nil
            return current
        }
        task?.cancel()
    }

    public func pause() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            isPausedState = true
            let current = loopTask
            loopTask = nil
            return current
        }
        task?.cancel()
    }

    public func resume(triggerImmediately: Bool = true) {
        lock.withLock {
            isPausedState = false
            guard isStarted, loopTask == nil else { return }
            spawnLoopTaskUnlocked(triggerImmediately: triggerImmediately)
        }
    }

    private func spawnLoopTaskUnlocked(triggerImmediately: Bool) {
        let intervalNs = UInt64(max(5, config.pollIntervalSeconds) * 1_000_000_000)
        loopTask = Task.detached { [weak self] in
            guard let self else { return }
            if triggerImmediately {
                await self.triggerNow()
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                if Task.isCancelled { break }
                await self.triggerNow()
            }
        }
    }

    @discardableResult
    public func triggerNow() async -> [QuotaReport] {
        let shouldRun = lock.withLock { () -> Bool in
            if isCollecting { return false }
            isCollecting = true
            return true
        }
        guard shouldRun else { return [] }
        defer {
            lock.withLock {
                isCollecting = false
            }
        }

        let now = Date()
        let machineId = config.machineId
        let activeAdapters = adapters
        let reporterClient = reporter
        let hubUrl = config.hubUrl

        let collected = await withTaskGroup(of: [QuotaReport].self) { group in
            for adapter in activeAdapters {
                group.addTask {
                    do {
                        return try await adapter.collect(machineId: machineId, now: now)
                    } catch {
                        fputs("[Collector] Adapter '\(adapter.adapterName)' failed: \(error.localizedDescription)\n", stderr)
                        if let provider = adapter.defaultProvider {
                            return [QuotaReport(
                                machineId: machineId,
                                accountId: "\(provider.rawValue)-error",
                                accountLabel: provider.defaultShortName,
                                provider: provider,
                                plan: "Unknown",
                                status: .error,
                                errorMessage: error.localizedDescription,
                                windows: [],
                                costUsdToday: 0,
                                fetchedAt: ISO8601Helper.formatFractional(now),
                                source: .cliStatus
                            )]
                        }
                        return []
                    }
                }
            }

            var merged: [QuotaReport] = []
            for await chunk in group where !chunk.isEmpty {
                merged.append(contentsOf: chunk)
                do {
                    try await reporterClient.send(reports: chunk)
                } catch {
                    fputs("[Collector] Failed to report to Hub (\(hubUrl)): \(error.localizedDescription)\n", stderr)
                }
            }
            return merged
        }

        return collected
    }
}
