import Foundation

/// Aggregates stored quota rows into deduplicated, UI-ready account cards,
/// timeline cycles, machine health records, and dispatch recommendations.
public enum QuotaAggregator {
    public struct PoolKey: Hashable {
        public let accountId: String
        public let provider: Provider
    }

    public static func aggregate(
        store: SQLiteQuotaStore,
        now: Date = Date(),
        offlineThresholdSeconds: Double = 300
    ) throws -> AggregatedQuotasResponse {
        let machines = try store.fetchMachines()
        let latestRows = try store.fetchAllAccountLatest()
        let historyStart = now.addingTimeInterval(-35 * 86400)
        let snapshots = try store.fetchSnapshots(since: historyStart)
        return aggregate(
            machines: machines,
            latestRows: latestRows,
            snapshots: snapshots,
            now: now,
            offlineThresholdSeconds: offlineThresholdSeconds
        )
    }

    public static func aggregate(
        machines: [StoredMachineRow],
        latestRows: [StoredLatestRow],
        snapshots: [StoredSnapshotRow],
        now: Date = Date(),
        offlineThresholdSeconds: Double = 300
    ) -> AggregatedQuotasResponse {
        var machineOfflineById: [String: Bool] = [:]
        let machineRecords: [MachineRecord] = machines.map { row in
            let lastSeenDate = ISO8601Helper.parse(row.lastSeenAt) ?? Date.distantPast
            let isOffline = now.timeIntervalSince(lastSeenDate) > offlineThresholdSeconds
            machineOfflineById[row.machineId] = isOffline
            return MachineRecord(
                machineId: row.machineId,
                firstSeenAt: row.firstSeenAt,
                lastSeenAt: row.lastSeenAt,
                isOffline: isOffline
            )
        }

        // Group latest reports by (account_id, provider).
        // Shared pool: multiple machines reporting the same (account_id, provider)
        // merge into one card taking the latest fetched_at (never summing `used`).
        let groupedLatest = Dictionary(grouping: latestRows) { row in
            PoolKey(accountId: row.accountId, provider: row.report.provider)
        }
        let groupedSnapshots = Dictionary(grouping: snapshots) { row in
            PoolKey(accountId: row.accountId, provider: row.report.provider)
        }

        var cards: [AggregatedAccountCard] = []
        cards.reserveCapacity(groupedLatest.count)

        for (key, rows) in groupedLatest {
            guard let winner = rows.max(by: { lhs, rhs in
                let lDate = ISO8601Helper.parse(lhs.fetchedAt) ?? lhs.report.fetchedDate ?? .distantPast
                let rDate = ISO8601Helper.parse(rhs.fetchedAt) ?? rhs.report.fetchedDate ?? .distantPast
                return lDate < rDate
            }) else {
                continue
            }

            let reportingMachines = Array(Set(rows.map(\.machineId))).sorted()
            let onlineMachines = reportingMachines.filter { !(machineOfflineById[$0] ?? true) }
            let isCardOffline = onlineMachines.isEmpty

            let winningReport = winner.report
            let sortedWindows = winningReport.windows.sorted { $0.windowType.sortOrder < $1.windowType.sortOrder }
            let aggregatedWindows = sortedWindows.map { computeAggregatedWindow($0, now: now) }

            let accountSnapshots = groupedSnapshots[key] ?? []
            let cycles5h = buildTimelineCycles(
                windowType: .h5,
                currentWindow: aggregatedWindows.first { $0.windowType == .h5 },
                snapshots: accountSnapshots,
                now: now
            )
            let cycles7d = buildTimelineCycles(
                windowType: .d7,
                currentWindow: aggregatedWindows.first { $0.windowType == .d7 },
                snapshots: accountSnapshots,
                now: now
            )

            let badge = computeBadge(
                status: winningReport.status,
                isOffline: isCardOffline,
                windows: aggregatedWindows
            )

            let card = AggregatedAccountCard(
                id: "\(key.provider.rawValue)::\(key.accountId)",
                accountId: key.accountId,
                accountLabel: winningReport.accountLabel,
                shortLabel: deriveShortLabel(
                    provider: key.provider,
                    accountId: key.accountId,
                    accountLabel: winningReport.accountLabel,
                    allKeysInProvider: groupedLatest.keys.filter { $0.provider == key.provider }.count
                ),
                provider: key.provider,
                plan: winningReport.plan,
                status: winningReport.status,
                errorMessage: winningReport.errorMessage,
                isOffline: isCardOffline,
                source: winningReport.source,
                costUsdToday: winningReport.costUsdToday,
                fetchedAt: winningReport.fetchedAt,
                primaryMachineId: winningReport.machineId,
                reportingMachines: reportingMachines,
                onlineMachines: onlineMachines,
                windows: aggregatedWindows,
                cycles5h: cycles5h,
                cycles7d: cycles7d,
                badgeText: badge.text,
                badgeTone: badge.tone
            )
            cards.append(card)
        }

        cards.sort { lhs, rhs in
            if lhs.provider.sortOrder != rhs.provider.sortOrder {
                return lhs.provider.sortOrder < rhs.provider.sortOrder
            }
            return lhs.accountId < rhs.accountId
        }

        let recommendedLabels = computeRecommendations(from: cards)

        return AggregatedQuotasResponse(
            serverTime: ISO8601Helper.formatFractional(now),
            accounts: cards,
            machines: machineRecords,
            recommendedLabels: recommendedLabels
        )
    }

    // MARK: - Window & Density Calculations

    public static func computeAggregatedWindow(_ window: QuotaWindow, now: Date) -> AggregatedWindow {
        let usedPct = window.usagePercent
        guard let resetDate = window.resetDate else {
            return AggregatedWindow(
                windowType: window.windowType,
                used: window.used,
                limit: window.limit,
                unit: window.unit,
                usedPercent: usedPct,
                pacePercent: 0,
                densityPercent: usedPct,
                rateRatio: usedPct / 100.0,
                resetAt: window.resetAt
            )
        }

        let duration = window.windowType.durationSeconds
        let startDate = resetDate.addingTimeInterval(-duration)

        let elapsed = max(0, min(duration, now.timeIntervalSince(startDate)))
        let pacePct = min(100, max(0, (elapsed / duration) * 100.0))

        let elapsedRatio = max(0.05, elapsed / duration)
        let rateRatio = (usedPct / 100.0) / elapsedRatio
        let densityPct = usedPct <= 0 ? 0 : min(100.0, rateRatio * 100.0)

        return AggregatedWindow(
            windowType: window.windowType,
            used: window.used,
            limit: window.limit,
            unit: window.unit,
            usedPercent: usedPct,
            pacePercent: pacePct,
            densityPercent: densityPct,
            rateRatio: rateRatio,
            resetAt: window.resetAt
        )
    }

    private static func buildTimelineCycles(
        windowType: WindowType,
        currentWindow: AggregatedWindow?,
        snapshots: [StoredSnapshotRow],
        now: Date
    ) -> [TimelineCycle] {
        let duration = windowType.durationSeconds
        let bucketTolerance: TimeInterval = windowType == .h5 ? 600 : 7200

        struct BucketEntry {
            var resetDate: Date
            var fetchedDate: Date
            var usedPercent: Double
        }

        var buckets: [Int64: BucketEntry] = [:]

        for snap in snapshots {
            guard let win = snap.report.windows.first(where: { $0.windowType == windowType }),
                  let resetDate = win.resetDate else {
                continue
            }
            let fetchedDate = ISO8601Helper.parse(snap.fetchedAt) ?? snap.report.fetchedDate ?? Date.distantPast
            let bucketKey = Int64((resetDate.timeIntervalSince1970 / bucketTolerance).rounded())
            if let existing = buckets[bucketKey] {
                if fetchedDate >= existing.fetchedDate {
                    buckets[bucketKey] = BucketEntry(
                        resetDate: resetDate,
                        fetchedDate: fetchedDate,
                        usedPercent: win.usagePercent
                    )
                }
            } else {
                buckets[bucketKey] = BucketEntry(
                    resetDate: resetDate,
                    fetchedDate: fetchedDate,
                    usedPercent: win.usagePercent
                )
            }
        }

        // Ensure the winning current window always anchors the current cycle.
        let currentResetDate = currentWindow?.resetDate
        if let cur = currentWindow, let curReset = currentResetDate {
            let bucketKey = Int64((curReset.timeIntervalSince1970 / bucketTolerance).rounded())
            buckets[bucketKey] = BucketEntry(
                resetDate: curReset,
                fetchedDate: now,
                usedPercent: cur.usedPercent
            )
        }

        let sortedEntries = buckets.values.sorted { $0.resetDate < $1.resetDate }
        var cycles: [TimelineCycle] = []

        for entry in sortedEntries {
            let startDate = entry.resetDate.addingTimeInterval(-duration)
            let isCurrent: Bool
            if let curReset = currentResetDate {
                isCurrent = abs(entry.resetDate.timeIntervalSince(curReset)) < bucketTolerance
            } else {
                isCurrent = (startDate <= now && now <= entry.resetDate)
            }

            let densityPct: Double
            let rateRatio: Double
            if entry.usedPercent <= 0 {
                densityPct = 0
                rateRatio = 0
            } else if isCurrent {
                let elapsed = max(0, min(duration, now.timeIntervalSince(startDate)))
                let elapsedRatio = max(0.05, elapsed / duration)
                rateRatio = (entry.usedPercent / 100.0) / elapsedRatio
                densityPct = min(100, rateRatio * 100)
            } else {
                densityPct = entry.usedPercent
                rateRatio = entry.usedPercent / 100.0
            }

            cycles.append(TimelineCycle(
                id: "\(windowType.rawValue)-\(Int64(entry.resetDate.timeIntervalSince1970))",
                startAt: ISO8601Helper.format(startDate),
                endAt: ISO8601Helper.format(entry.resetDate),
                usedPercent: entry.usedPercent,
                densityPercent: densityPct,
                rateRatio: rateRatio,
                isCurrent: isCurrent
            ))
        }

        // Append one upcoming empty cycle after the latest cycle (only if an active reset cycle exists).
        if currentResetDate != nil, let lastEnd = cycles.last?.endDate {
            let nextStart = lastEnd
            let nextEnd = nextStart.addingTimeInterval(duration)
            cycles.append(TimelineCycle(
                id: "\(windowType.rawValue)-next-\(Int64(nextEnd.timeIntervalSince1970))",
                startAt: ISO8601Helper.format(nextStart),
                endAt: ISO8601Helper.format(nextEnd),
                usedPercent: 0,
                densityPercent: 0,
                rateRatio: 0,
                isCurrent: false
            ))
        }

        return cycles
    }

    private static func computeBadge(
        status: QuotaStatus,
        isOffline: Bool,
        windows: [AggregatedWindow]
    ) -> (text: String, tone: BadgeTone) {
        if isOffline {
            return ("离线", .zinc)
        }
        switch status {
        case .authExpired:
            return ("鉴权失效", .red)
        case .error:
            return ("异常", .red)
        case .stale:
            return ("数据陈旧", .amber)
        case .ok:
            let peakUsage = windows.map(\.usedPercent).max() ?? 0
            if peakUsage >= 75 {
                return ("偏高", .amber)
            } else if peakUsage < 25 {
                return ("优先用", .sky)
            } else {
                return ("充裕", .emerald)
            }
        }
    }

    private static func deriveShortLabel(
        provider: Provider,
        accountId: String,
        accountLabel: String,
        allKeysInProvider: Int
    ) -> String {
        if provider == .agy {
            if accountId == "agy-gemini" { return "agy·Gem" }
            if accountId == "agy-3p" { return "agy·3P" }
        }
        if allKeysInProvider <= 1 {
            return provider.defaultShortName
        }
        let suffix = accountId
            .replacingOccurrences(of: "\(provider.rawValue)-", with: "")
            .prefix(8)
        return suffix.isEmpty ? provider.defaultShortName : "\(provider.defaultShortName)·\(suffix)"
    }

    private static func computeRecommendations(from cards: [AggregatedAccountCard]) -> [String] {
        let healthy = cards.filter { !$0.isOffline && $0.status == .ok }
        let ranked = healthy.sorted { lhs, rhs in
            pressureScore(lhs) < pressureScore(rhs)
        }
        return Array(ranked.prefix(2).map(\.shortLabel))
    }

    private static func pressureScore(_ card: AggregatedAccountCard) -> Double {
        let h5 = card.window(.h5)?.usedPercent ?? card.window(.daily)?.usedPercent ?? 50
        let d7 = card.window(.d7)?.usedPercent ?? card.window(.monthly)?.usedPercent ?? 50
        return h5 * 0.65 + d7 * 0.35
    }

    public struct WeeklyUsageBarItem: Sendable, Equatable {
        public let accountId: String
        public let shortLabel: String
        public let provider: Provider
        public let usedPercent: Double

        public init(accountId: String, shortLabel: String, provider: Provider, usedPercent: Double) {
            self.accountId = accountId
            self.shortLabel = shortLabel
            self.provider = provider
            self.usedPercent = min(100, max(0, usedPercent))
        }

        public var fillFraction: Double {
            min(1.0, max(0.0, usedPercent / 100.0))
        }
    }

    /// Selects the top `limit` accounts ordered by weekly (`7d`) usage percentage descending.
    public static func topWeeklyUsageItems(
        from accounts: [AggregatedAccountCard],
        limit: Int = 3
    ) -> [WeeklyUsageBarItem] {
        guard limit > 0 else { return [] }
        let items = accounts.map { card -> WeeklyUsageBarItem in
            let weeklyPct = card.window(.d7)?.usedPercent
                ?? card.window(.monthly)?.usedPercent
                ?? card.window(.h5)?.usedPercent
                ?? 0
            return WeeklyUsageBarItem(
                accountId: card.accountId,
                shortLabel: card.shortLabel,
                provider: card.provider,
                usedPercent: weeklyPct
            )
        }
        let sorted = items.sorted { lhs, rhs in
            if lhs.usedPercent != rhs.usedPercent {
                return lhs.usedPercent > rhs.usedPercent
            }
            if lhs.provider.sortOrder != rhs.provider.sortOrder {
                return lhs.provider.sortOrder < rhs.provider.sortOrder
            }
            return lhs.accountId < rhs.accountId
        }
        return Array(sorted.prefix(limit))
    }
}
