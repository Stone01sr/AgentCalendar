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
        offlineThresholdSeconds: Double = 300,
        onlyMachineId: String? = nil
    ) throws -> AggregatedQuotasResponse {
        let machines = try store.fetchMachines()
        let latestRows = try store.fetchAllAccountLatest()
        let historyStart = now.addingTimeInterval(-35 * 86400)
        let cycles = try store.fetchCycles(since: historyStart)
        let slices = try store.fetchCycleSlices(since: historyStart)
        let hourlySpend = try store.fetchHourlySpend(since: historyStart)
        return aggregate(
            machines: machines,
            latestRows: latestRows,
            cycles: cycles,
            slices: slices,
            hourlySpend: hourlySpend,
            now: now,
            offlineThresholdSeconds: offlineThresholdSeconds,
            onlyMachineId: onlyMachineId
        )
    }

    public static func aggregate(
        machines: [StoredMachineRow],
        latestRows: [StoredLatestRow],
        cycles: [StoredCycleRow],
        slices: [StoredCycleSliceRow] = [],
        hourlySpend: [StoredHourlySpendRow] = [],
        now: Date = Date(),
        offlineThresholdSeconds: Double = 300,
        onlyMachineId: String? = nil
    ) -> AggregatedQuotasResponse {
        let filteredMachines: [StoredMachineRow]
        let filteredLatestRows: [StoredLatestRow]
        let filteredCycles: [StoredCycleRow]
        let filteredSlices: [StoredCycleSliceRow]
        let filteredSpend: [StoredHourlySpendRow]
        if let targetMachine = onlyMachineId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetMachine.isEmpty {
            filteredMachines = machines.filter { $0.machineId == targetMachine }
            filteredLatestRows = latestRows.filter { $0.machineId == targetMachine }
            filteredCycles = cycles.filter { $0.machineId == targetMachine }
            filteredSlices = slices.filter { $0.machineId == targetMachine }
            filteredSpend = hourlySpend.filter { $0.machineId == targetMachine }
        } else {
            filteredMachines = machines
            filteredLatestRows = latestRows
            filteredCycles = cycles
            filteredSlices = slices
            filteredSpend = hourlySpend
        }

        var machineOfflineById: [String: Bool] = [:]
        let machineRecords: [MachineRecord] = filteredMachines.map { row in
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

        var hasOnlineHealthyAgyGroup = false
        var latestHealthyAgyDateByMachine: [String: Date] = [:]
        for row in filteredLatestRows where row.report.provider == .agy && row.accountId != "agy-cli" && row.report.status == .ok {
            if !(machineOfflineById[row.machineId] ?? true) {
                hasOnlineHealthyAgyGroup = true
            }
            let rowDate = ISO8601Helper.parse(row.fetchedAt) ?? row.report.fetchedDate ?? .distantPast
            if let existing = latestHealthyAgyDateByMachine[row.machineId] {
                if rowDate > existing {
                    latestHealthyAgyDateByMachine[row.machineId] = rowDate
                }
            } else {
                latestHealthyAgyDateByMachine[row.machineId] = rowDate
            }
        }

        let effectiveLatestRows = filteredLatestRows.filter { row in
            guard row.report.provider == .agy && row.accountId == "agy-cli" && row.report.windows.isEmpty else {
                return true
            }
            if hasOnlineHealthyAgyGroup {
                return false
            }
            if let healthyDate = latestHealthyAgyDateByMachine[row.machineId] {
                let cliDate = ISO8601Helper.parse(row.fetchedAt) ?? row.report.fetchedDate ?? .distantPast
                if cliDate <= healthyDate {
                    return false
                }
            }
            return true
        }

        // Group latest reports by (account_id, provider).
        // Shared pool: multiple machines reporting the same (account_id, provider)
        // merge into one card taking the latest fetched_at (never summing `used`).
        let groupedLatest = Dictionary(grouping: effectiveLatestRows) { row in
            PoolKey(accountId: row.accountId, provider: row.report.provider)
        }
        var groupedCycles: [PoolKey: [StoredCycleRow]] = [:]
        for row in filteredCycles {
            guard let provider = Provider(rawValue: row.provider) else { continue }
            groupedCycles[PoolKey(accountId: row.accountId, provider: provider), default: []].append(row)
        }
        var groupedSlices: [PoolKey: [StoredCycleSliceRow]] = [:]
        for row in filteredSlices {
            guard let provider = Provider(rawValue: row.provider) else { continue }
            groupedSlices[PoolKey(accountId: row.accountId, provider: provider), default: []].append(row)
        }
        // Spend is additive across machines for the same (account_id, provider, hour_ts).
        var groupedSpend: [PoolKey: [Int64: (costUsd: Double, totalTokens: Int64)]] = [:]
        for row in filteredSpend {
            guard let provider = Provider(rawValue: row.provider) else { continue }
            let poolKey = PoolKey(accountId: row.accountId, provider: provider)
            var existing = groupedSpend[poolKey, default: [:]][row.hourTs] ?? (0, 0)
            existing.costUsd += row.costUsd
            existing.totalTokens += row.totalTokens
            groupedSpend[poolKey, default: [:]][row.hourTs] = existing
        }

        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let spend30dStart = now.addingTimeInterval(-30 * 86400)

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
            let accountCycles = groupedCycles[key] ?? []
            let accountSlices = groupedSlices[key] ?? []
            let accountSpend = groupedSpend[key] ?? [:]

            let aggregatedWindows = sortedWindows.map { win -> AggregatedWindow in
                let base = computeAggregatedWindow(win, now: now)
                guard let resetDate = base.resetDate else { return base }
                let cycleStart = resetDate.addingTimeInterval(-win.windowType.durationSeconds)
                let (cycleCost, cycleTokens) = sumCycleSpend(from: cycleStart, to: resetDate, hourlyMap: accountSpend)

                guard win.windowType.supportsBreakdownSlices else {
                    return computeAggregatedWindow(
                        win,
                        now: now,
                        costUsd: cycleCost,
                        totalTokens: cycleTokens
                    )
                }

                let (breakdown, untracked) = buildUsageBreakdown(
                    windowType: win.windowType,
                    resetDate: resetDate,
                    usedPercent: base.usedPercent,
                    slices: accountSlices,
                    hourlySpend: accountSpend,
                    now: now,
                    calendar: calendar
                )
                return computeAggregatedWindow(
                    win,
                    now: now,
                    breakdown: breakdown,
                    untrackedBaselinePercent: untracked,
                    costUsd: cycleCost,
                    totalTokens: cycleTokens
                )
            }

            let cycles5h = buildTimelineCycles(
                windowType: .h5,
                currentWindow: aggregatedWindows.first { $0.windowType == .h5 },
                cycles: accountCycles,
                slices: accountSlices,
                hourlySpend: accountSpend,
                now: now,
                calendar: calendar
            )
            let cycles7d = buildTimelineCycles(
                windowType: .d7,
                currentWindow: aggregatedWindows.first { $0.windowType == .d7 },
                cycles: accountCycles,
                slices: accountSlices,
                hourlySpend: accountSpend,
                now: now,
                calendar: calendar
            )

            let badge = computeBadge(
                status: winningReport.status,
                isOffline: isCardOffline,
                windows: aggregatedWindows
            )

            let (cost30d, tokens30d) = sumWindowOverlapSpend(from: spend30dStart, to: now, hourlyMap: accountSpend)
            let (todaySpendCost, _) = sumWindowOverlapSpend(from: todayStart, to: now, hourlyMap: accountSpend)
            let effectiveTodayCost = accountSpend.isEmpty ? winningReport.costUsdToday : round2(todaySpendCost)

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
                costUsdToday: effectiveTodayCost,
                costUsd30d: round2(cost30d),
                totalTokens30d: tokens30d,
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

        cards = disambiguateLabels(cards)
        let recommendedLabels = computeRecommendations(from: cards)
        let spendSummary30d = buildSpendSummary30d(
            from: cards,
            windowStart: spend30dStart,
            now: now
        )

        return AggregatedQuotasResponse(
            serverTime: ISO8601Helper.formatFractional(now),
            accounts: cards,
            machines: machineRecords,
            recommendedLabels: recommendedLabels,
            spendSummary30d: spendSummary30d
        )
    }

    // MARK: - Window & Density Calculations

    public static func computeAggregatedWindow(
        _ window: QuotaWindow,
        now: Date,
        breakdown: [UsageBreakdownSlice] = [],
        untrackedBaselinePercent: Double = 0,
        costUsd: Double = 0,
        totalTokens: Int64 = 0
    ) -> AggregatedWindow {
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
                resetAt: window.resetAt,
                breakdown: breakdown,
                untrackedBaselinePercent: untrackedBaselinePercent,
                costUsd: round2(costUsd),
                totalTokens: totalTokens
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
            resetAt: window.resetAt,
            breakdown: breakdown,
            untrackedBaselinePercent: untrackedBaselinePercent,
            costUsd: round2(costUsd),
            totalTokens: totalTokens
        )
    }

    private static func buildTimelineCycles(
        windowType: WindowType,
        currentWindow: AggregatedWindow?,
        cycles storedCycles: [StoredCycleRow],
        slices: [StoredCycleSliceRow],
        hourlySpend: [Int64: (costUsd: Double, totalTokens: Int64)],
        now: Date,
        calendar: Calendar
    ) -> [TimelineCycle] {
        let duration = windowType.durationSeconds
        let bucketTolerance = windowType.cycleBucketTolerance

        struct BucketEntry {
            var resetDate: Date
            var fetchedDate: Date
            var usedPercent: Double
        }

        var buckets: [Int64: BucketEntry] = [:]

        for row in storedCycles where row.windowType == windowType.rawValue {
            guard let resetDate = ISO8601Helper.parse(row.resetAt) else { continue }
            let fetchedDate = ISO8601Helper.parse(row.fetchedAt) ?? Date.distantPast
            let bucketKey = windowType.resetBucket(for: resetDate)
            if let existing = buckets[bucketKey] {
                if fetchedDate >= existing.fetchedDate {
                    buckets[bucketKey] = BucketEntry(
                        resetDate: resetDate,
                        fetchedDate: fetchedDate,
                        usedPercent: row.usedPercent
                    )
                }
            } else {
                buckets[bucketKey] = BucketEntry(
                    resetDate: resetDate,
                    fetchedDate: fetchedDate,
                    usedPercent: row.usedPercent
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
        let h5Cutoff = now.addingTimeInterval(-48 * 3600)

        struct CandidateCycle {
            let entry: BucketEntry
            let startDate: Date
            let isCurrent: Bool
        }

        var candidates: [CandidateCycle] = []
        candidates.reserveCapacity(sortedEntries.count)
        for entry in sortedEntries {
            let startDate = entry.resetDate.addingTimeInterval(-duration)
            let isCurrent: Bool
            if let curReset = currentResetDate {
                isCurrent = abs(entry.resetDate.timeIntervalSince(curReset)) < bucketTolerance
            } else {
                isCurrent = (startDate <= now && now <= entry.resetDate)
            }
            if windowType == .h5 && !isCurrent && entry.resetDate < h5Cutoff {
                continue
            }
            candidates.append(CandidateCycle(entry: entry, startDate: startDate, isCurrent: isCurrent))
        }

        // Deduplicate overlapping cycles (e.g. rolling 0% placeholder reset_at windows)
        var deduped: [CandidateCycle] = []
        deduped.reserveCapacity(candidates.count)
        for cand in candidates {
            if let prev = deduped.last {
                let overlap = prev.entry.resetDate.timeIntervalSince(cand.startDate)
                let isIdleOverlap = (!cand.isCurrent && cand.entry.usedPercent <= 0 && overlap > 0.1 * duration)
                    || (!prev.isCurrent && prev.entry.usedPercent <= 0 && overlap > 0.1 * duration)
                if overlap > 0.6 * duration || isIdleOverlap {
                    let candWins: Bool
                    if cand.isCurrent != prev.isCurrent {
                        candWins = cand.isCurrent
                    } else if (cand.entry.usedPercent > 0) != (prev.entry.usedPercent > 0) {
                        candWins = cand.entry.usedPercent > 0
                    } else if cand.entry.usedPercent != prev.entry.usedPercent {
                        candWins = cand.entry.usedPercent > prev.entry.usedPercent
                    } else {
                        candWins = cand.entry.fetchedDate >= prev.entry.fetchedDate
                    }
                    if candWins {
                        deduped[deduped.count - 1] = cand
                    }
                    continue
                }
            }
            deduped.append(cand)
        }

        var cycles: [TimelineCycle] = []
        cycles.reserveCapacity(deduped.count + 1)

        for item in deduped {
            let entry = item.entry
            let startDate = item.startDate
            let isCurrent = item.isCurrent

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

            let (cycleCost, cycleTokens) = sumCycleSpend(from: startDate, to: entry.resetDate, hourlyMap: hourlySpend)
            let cycleBreakdown: [UsageBreakdownSlice]
            let untrackedBaseline: Double
            if isCurrent, let cur = currentWindow {
                cycleBreakdown = cur.breakdown
                untrackedBaseline = cur.untrackedBaselinePercent
            } else {
                let built = buildUsageBreakdown(
                    windowType: windowType,
                    resetDate: entry.resetDate,
                    usedPercent: entry.usedPercent,
                    slices: slices,
                    hourlySpend: hourlySpend,
                    now: now,
                    calendar: calendar
                )
                cycleBreakdown = built.slices
                untrackedBaseline = built.untrackedBaseline
            }

            cycles.append(TimelineCycle(
                id: "\(windowType.rawValue)-\(Int64(entry.resetDate.timeIntervalSince1970))",
                startAt: ISO8601Helper.format(startDate),
                endAt: ISO8601Helper.format(entry.resetDate),
                usedPercent: entry.usedPercent,
                densityPercent: densityPct,
                rateRatio: rateRatio,
                isCurrent: isCurrent,
                breakdown: cycleBreakdown,
                untrackedBaselinePercent: untrackedBaseline,
                costUsd: round2(cycleCost),
                totalTokens: cycleTokens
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

    public static func buildUsageBreakdown(
        windowType: WindowType,
        currentWindow: AggregatedWindow?,
        slices: [StoredCycleSliceRow],
        now: Date,
        calendar: Calendar = .current
    ) -> (slices: [UsageBreakdownSlice], untrackedBaseline: Double) {
        guard let cur = currentWindow, let resetDate = cur.resetDate else {
            return ([], 0)
        }
        return buildUsageBreakdown(
            windowType: windowType,
            resetDate: resetDate,
            usedPercent: cur.usedPercent,
            slices: slices,
            hourlySpend: [:],
            now: now,
            calendar: calendar
        )
    }

    public static func buildUsageBreakdown(
        windowType: WindowType,
        resetDate: Date,
        usedPercent: Double,
        slices: [StoredCycleSliceRow],
        hourlySpend: [Int64: (costUsd: Double, totalTokens: Int64)],
        now: Date,
        calendar: Calendar = .current
    ) -> (slices: [UsageBreakdownSlice], untrackedBaseline: Double) {
        guard windowType.supportsBreakdownSlices else {
            return ([], 0)
        }

        let targetBucket = windowType.resetBucket(for: resetDate)
        let cycleStart = resetDate.addingTimeInterval(-windowType.durationSeconds)

        struct MergedSlice {
            var firstUsed: Double
            var firstFetched: String
            var lastUsed: Double
            var lastFetched: String
            var maxUsed: Double
        }

        var mergedByTs: [Int64: MergedSlice] = [:]
        for row in slices where row.windowType == windowType.rawValue && abs(row.resetBucket - targetBucket) <= 1 {
            if var existing = mergedByTs[row.sliceStartTs] {
                if row.firstFetchedAt < existing.firstFetched {
                    existing.firstFetched = row.firstFetchedAt
                    existing.firstUsed = row.firstUsedPercent
                }
                if row.lastFetchedAt >= existing.lastFetched {
                    existing.lastFetched = row.lastFetchedAt
                    existing.lastUsed = row.lastUsedPercent
                }
                existing.maxUsed = max(existing.maxUsed, row.maxUsedPercent)
                mergedByTs[row.sliceStartTs] = existing
            } else {
                mergedByTs[row.sliceStartTs] = MergedSlice(
                    firstUsed: row.firstUsedPercent,
                    firstFetched: row.firstFetchedAt,
                    lastUsed: row.lastUsedPercent,
                    lastFetched: row.lastFetchedAt,
                    maxUsed: row.maxUsedPercent
                )
            }
        }

        // Ensure the current slot reflects the winning current window even on the very first report.
        if now >= cycleStart.addingTimeInterval(-3600),
           now <= resetDate.addingTimeInterval(3600),
           let nowSlot = windowType.sliceStartDate(for: now, calendar: calendar) {
            let nowTs = Int64(nowSlot.timeIntervalSince1970)
            let nowISO = ISO8601Helper.formatFractional(now)
            if var existing = mergedByTs[nowTs] {
                if nowISO >= existing.lastFetched {
                    existing.lastUsed = max(existing.lastUsed, usedPercent)
                    existing.lastFetched = nowISO
                }
                existing.maxUsed = max(existing.maxUsed, usedPercent)
                mergedByTs[nowTs] = existing
            } else {
                mergedByTs[nowTs] = MergedSlice(
                    firstUsed: usedPercent,
                    firstFetched: nowISO,
                    lastUsed: usedPercent,
                    lastFetched: nowISO,
                    maxUsed: usedPercent
                )
            }
        }

        var slotStarts: [Date] = []
        switch windowType {
        case .h5:
            var cursor = calendar.dateInterval(of: .hour, for: cycleStart)?.start ?? cycleStart
            while cursor < resetDate && slotStarts.count < 6 {
                slotStarts.append(cursor)
                cursor = calendar.date(byAdding: .hour, value: 1, to: cursor) ?? cursor.addingTimeInterval(3600)
            }
        case .d7:
            var cursor = calendar.startOfDay(for: cycleStart)
            while cursor < resetDate && slotStarts.count < 8 {
                slotStarts.append(cursor)
                cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor.addingTimeInterval(86400)
            }
        case .daily, .monthly:
            return ([], 0)
        }

        guard !slotStarts.isEmpty else { return ([], 0) }

        let nowSlotStart = windowType.sliceStartDate(for: now, calendar: calendar)
        let slotData: [MergedSlice?] = slotStarts.map { mergedByTs[Int64($0.timeIntervalSince1970)] }

        var slotEnds: [Date] = []
        var slotLabels: [String] = []
        var slotSpends: [(costUsd: Double, totalTokens: Int64)] = []
        slotEnds.reserveCapacity(slotStarts.count)
        slotLabels.reserveCapacity(slotStarts.count)
        slotSpends.reserveCapacity(slotStarts.count)

        for slotStart in slotStarts {
            let slotEnd: Date
            let label: String
            switch windowType {
            case .h5:
                slotEnd = calendar.date(byAdding: .hour, value: 1, to: slotStart) ?? slotStart.addingTimeInterval(3600)
                label = String(format: "%02d时", calendar.component(.hour, from: slotStart))
            case .d7:
                slotEnd = calendar.date(byAdding: .day, value: 1, to: slotStart) ?? slotStart.addingTimeInterval(86400)
                label = "\(calendar.component(.month, from: slotStart))/\(calendar.component(.day, from: slotStart))"
            case .daily, .monthly:
                continue
            }
            slotEnds.append(slotEnd)
            slotLabels.append(label)
            slotSpends.append(sumExactSlotSpend(from: slotStart, to: slotEnd, hourlyMap: hourlySpend))
        }

        let firstObservedIdx = slotData.firstIndex(where: { $0 != nil })
        let hasAnySpend = slotSpends.contains { $0.costUsd > 0 || $0.totalTokens > 0 }

        guard firstObservedIdx != nil || hasAnySpend else {
            return ([], round1(usedPercent))
        }

        let untrackedBaseline: Double
        var runningCumulative: Double
        if let firstIdx = firstObservedIdx {
            if firstIdx == 0 {
                untrackedBaseline = 0
                runningCumulative = 0
            } else {
                let firstSlot = slotData[firstIdx]!
                untrackedBaseline = round1(firstSlot.firstUsed)
                runningCumulative = firstSlot.firstUsed
            }
        } else {
            untrackedBaseline = 0
            runningCumulative = 0
        }

        var output: [UsageBreakdownSlice] = []
        output.reserveCapacity(slotStarts.count)

        for (idx, slotStart) in slotStarts.enumerated() {
            let slotEnd = slotEnds[idx]
            let label = slotLabels[idx]
            let slotSpend = slotSpends[idx]

            let isCurrent = (nowSlotStart == slotStart) && (now <= resetDate)
            let isFuture = (slotStart > now) && !isCurrent

            let consumed: Double
            let endUsed: Double?

            if let merged = slotData[idx] {
                let targetEnd = max(runningCumulative, merged.lastUsed)
                consumed = max(0, targetEnd - runningCumulative)
                runningCumulative = targetEnd
                endUsed = round1(targetEnd)
            } else {
                consumed = 0
                endUsed = nil
            }

            let hasData = (slotData[idx] != nil) || (slotSpend.costUsd > 0 || slotSpend.totalTokens > 0)

            output.append(UsageBreakdownSlice(
                id: ISO8601Helper.format(slotStart),
                startAt: ISO8601Helper.format(slotStart),
                endAt: ISO8601Helper.format(slotEnd),
                label: label,
                consumedPercent: round1(consumed),
                endUsedPercent: endUsed,
                isCurrent: isCurrent,
                isFuture: isFuture,
                hasData: hasData,
                costUsd: round2(slotSpend.costUsd),
                totalTokens: slotSpend.totalTokens
            ))
        }

        return (output, untrackedBaseline)
    }

    private static func sumExactSlotSpend(
        from start: Date,
        to end: Date,
        hourlyMap: [Int64: (costUsd: Double, totalTokens: Int64)]
    ) -> (costUsd: Double, totalTokens: Int64) {
        let startTs = Int64(start.timeIntervalSince1970)
        let endTs = Int64(end.timeIntervalSince1970)
        var cost: Double = 0
        var tokens: Int64 = 0
        for (hourTs, entry) in hourlyMap where hourTs >= startTs && hourTs < endTs {
            cost += entry.costUsd
            tokens += entry.totalTokens
        }
        return (cost, tokens)
    }

    private static func sumCycleSpend(
        from start: Date,
        to end: Date,
        hourlyMap: [Int64: (costUsd: Double, totalTokens: Int64)]
    ) -> (costUsd: Double, totalTokens: Int64) {
        let startSec = start.timeIntervalSince1970
        let endSec = end.timeIntervalSince1970
        var cost: Double = 0
        var tokens: Int64 = 0
        for (hourTs, entry) in hourlyMap {
            let mid = Double(hourTs) + 1800.0
            if mid >= startSec && mid < endSec {
                cost += entry.costUsd
                tokens += entry.totalTokens
            }
        }
        return (cost, tokens)
    }

    private static func sumWindowOverlapSpend(
        from start: Date,
        to end: Date,
        hourlyMap: [Int64: (costUsd: Double, totalTokens: Int64)]
    ) -> (costUsd: Double, totalTokens: Int64) {
        let startSec = start.timeIntervalSince1970
        let endSec = end.timeIntervalSince1970
        var cost: Double = 0
        var tokens: Int64 = 0
        for (hourTs, entry) in hourlyMap {
            let hStart = Double(hourTs)
            let hEnd = hStart + 3600.0
            if hEnd > startSec && hStart <= endSec {
                cost += entry.costUsd
                tokens += entry.totalTokens
            }
        }
        return (cost, tokens)
    }

    private static func buildSpendSummary30d(
        from cards: [AggregatedAccountCard],
        windowStart: Date,
        now: Date
    ) -> SpendSummary30d {
        let totalCost = cards.reduce(0.0) { $0 + $1.costUsd30d }
        let totalTokens = cards.reduce(Int64(0)) { $0 + $1.totalTokens30d }
        let todayCost = cards.reduce(0.0) { $0 + $1.costUsdToday }

        let items: [AgentSpend30dItem] = cards.map { card in
            let share = totalCost > 0 ? (card.costUsd30d / totalCost) * 100.0 : 0
            return AgentSpend30dItem(
                id: card.id,
                accountId: card.accountId,
                accountLabel: card.accountLabel,
                shortLabel: card.shortLabel,
                provider: card.provider,
                costUsd: round2(card.costUsd30d),
                totalTokens: card.totalTokens30d,
                sharePercent: round1(share),
                todayCostUsd: round2(card.costUsdToday)
            )
        }.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd {
                return lhs.costUsd > rhs.costUsd
            }
            if lhs.provider.sortOrder != rhs.provider.sortOrder {
                return lhs.provider.sortOrder < rhs.provider.sortOrder
            }
            return lhs.accountId < rhs.accountId
        }

        return SpendSummary30d(
            totalCostUsd: round2(totalCost),
            totalTokens: totalTokens,
            todayCostUsd: round2(todayCost),
            windowStartAt: ISO8601Helper.format(windowStart),
            windowEndAt: ISO8601Helper.format(now),
            agents: items
        )
    }

    private static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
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

    private static func disambiguateLabels(_ cards: [AggregatedAccountCard]) -> [AggregatedAccountCard] {
        var result = cards
        let groupedIndices = Dictionary(grouping: result.indices) { idx in
            result[idx].accountLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        func cleanAccountSuffix(for card: AggregatedAccountCard) -> String {
            let trimmed = card.accountId.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "\(card.provider.rawValue)-"
            if trimmed.lowercased().hasPrefix(prefix.lowercased()) {
                let dropped = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-").union(.whitespacesAndNewlines))
                if !dropped.isEmpty {
                    return dropped
                }
            }
            return trimmed.isEmpty ? card.accountId : trimmed
        }

        for indices in groupedIndices.values where indices.count > 1 {
            var machineCounts: [String: Int] = [:]
            var distinctMachines: Set<String> = []
            var shortLabelCounts: [String: Int] = [:]

            for idx in indices {
                let machine = result[idx].primaryMachineId.trimmingCharacters(in: .whitespacesAndNewlines)
                if !machine.isEmpty {
                    machineCounts[machine, default: 0] += 1
                    distinctMachines.insert(machine)
                }
                shortLabelCounts[result[idx].shortLabel, default: 0] += 1
            }

            var proposed: [(idx: Int, accountLabel: String, shortLabel: String)] = []
            proposed.reserveCapacity(indices.count)

            for idx in indices {
                let card = result[idx]
                let baseLabel = card.accountLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                let machine = card.primaryMachineId.trimmingCharacters(in: .whitespacesAndNewlines)
                let suffix = cleanAccountSuffix(for: card)

                let discriminator: String
                let shortDiscriminator: String
                if distinctMachines.count > 1 && !machine.isEmpty && machineCounts[machine] == 1 {
                    discriminator = machine
                    shortDiscriminator = machine
                } else if distinctMachines.count > 1 && !machine.isEmpty {
                    discriminator = "\(machine) (\(suffix))"
                    shortDiscriminator = suffix
                } else {
                    discriminator = suffix
                    shortDiscriminator = suffix
                }

                let newAccountLabel = "\(baseLabel) · \(discriminator)"
                let keepAgyShort = card.provider == .agy
                    && (card.accountId == "agy-gemini" || card.accountId == "agy-3p")
                    && shortLabelCounts[card.shortLabel] == 1
                let newShortLabel = keepAgyShort
                    ? card.shortLabel
                    : "\(card.provider.defaultShortName)·\(String(shortDiscriminator.prefix(8)))"

                proposed.append((idx: idx, accountLabel: newAccountLabel, shortLabel: newShortLabel))
            }

            // Guarantee strictly distinct accountLabels even in cross-provider or identical-suffix collisions.
            let labelCounts = Dictionary(grouping: proposed, by: \.accountLabel).mapValues(\.count)
            let providerLabelCounts = Dictionary(grouping: proposed) { item in
                "\(item.accountLabel)::\(result[item.idx].provider.rawValue)"
            }.mapValues(\.count)

            for item in proposed {
                let card = result[item.idx]
                var finalAccountLabel = item.accountLabel
                if (labelCounts[item.accountLabel] ?? 0) > 1 {
                    let sameProviderKey = "\(item.accountLabel)::\(card.provider.rawValue)"
                    if (providerLabelCounts[sameProviderKey] ?? 0) > 1 {
                        finalAccountLabel = "\(item.accountLabel) (\(card.accountId))"
                    } else {
                        finalAccountLabel = "\(item.accountLabel) (\(card.provider.defaultShortName))"
                    }
                }

                result[item.idx] = AggregatedAccountCard(
                    id: card.id,
                    accountId: card.accountId,
                    accountLabel: finalAccountLabel,
                    shortLabel: item.shortLabel,
                    provider: card.provider,
                    plan: card.plan,
                    status: card.status,
                    errorMessage: card.errorMessage,
                    isOffline: card.isOffline,
                    source: card.source,
                    costUsdToday: card.costUsdToday,
                    costUsd30d: card.costUsd30d,
                    totalTokens30d: card.totalTokens30d,
                    fetchedAt: card.fetchedAt,
                    primaryMachineId: card.primaryMachineId,
                    reportingMachines: card.reportingMachines,
                    onlineMachines: card.onlineMachines,
                    windows: card.windows,
                    cycles5h: card.cycles5h,
                    cycles7d: card.cycles7d,
                    badgeText: card.badgeText,
                    badgeTone: card.badgeTone
                )
            }
        }

        return result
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
