import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("QuotaAggregator Tests")
struct QuotaAggregatorTests {
    @Test("Shared pool deduplicates across machines by latest fetched_at without summing used")
    func sharedPoolDeduplication() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let earlier = now.addingTimeInterval(-60)
        let later = now.addingTimeInterval(-10)
        let reset = now.addingTimeInterval(7200)

        let macAReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-shared",
            accountLabel: "Claude Team Pool",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(windowType: .h5, used: 40, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(reset))
            ],
            costUsdToday: 2.0,
            fetchedAt: ISO8601Helper.formatFractional(earlier),
            source: .cliStatus
        )

        let macBReport = QuotaReport(
            machineId: "mac-b",
            accountId: "claude-shared",
            accountLabel: "Claude Team Pool",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(windowType: .h5, used: 55, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(reset))
            ],
            costUsdToday: 2.5,
            fetchedAt: ISO8601Helper.formatFractional(later),
            source: .cliStatus
        )

        try store.ingest(reports: [macAReport], receivedAt: earlier)
        try store.ingest(reports: [macBReport], receivedAt: later)

        let aggregated = try QuotaAggregator.aggregate(store: store, now: now, offlineThresholdSeconds: 300)
        #expect(aggregated.accounts.count == 1)

        let card = aggregated.accounts[0]
        #expect(card.primaryMachineId == "mac-b")
        #expect(card.reportingMachines == ["mac-a", "mac-b"])
        #expect(card.window(.h5)?.usedPercent == 55) // Must NOT be 40 + 55 = 95
        #expect(card.isOffline == false)
    }

    @Test("Different account_ids for same provider split into independent cards")
    func separateAccountsSplit() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(3600))

        let work = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-work",
            accountLabel: "Claude Work",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 30, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 1.0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .cliStatus
        )

        let personal = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-personal",
            accountLabel: "Claude Personal",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 70, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 3.0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .cliStatus
        )

        try store.ingest(reports: [work, personal], receivedAt: now)
        let aggregated = try QuotaAggregator.aggregate(store: store, now: now, offlineThresholdSeconds: 300)

        #expect(aggregated.accounts.count == 2)
        #expect(Set(aggregated.accounts.map(\.accountId)) == Set(["claude-work", "claude-personal"]))
    }

    @Test("Machine exceeding 5 minutes without report is marked offline while preserving last snapshot")
    func offlineMarkingAfterThreshold() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let reportTime = Date(timeIntervalSince1970: 1_760_000_000)
        let checkTime = reportTime.addingTimeInterval(301)

        let report = QuotaReport(
            machineId: "mac-remote",
            accountId: "agy-pro-main",
            accountLabel: "Antigravity (agy)",
            provider: .agy,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(
                    windowType: .h5,
                    used: 18,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(reportTime.addingTimeInterval(7200))
                )
            ],
            costUsdToday: 0.5,
            fetchedAt: ISO8601Helper.formatFractional(reportTime),
            source: .cliStatus
        )

        try store.ingest(reports: [report], receivedAt: reportTime)
        let aggregated = try QuotaAggregator.aggregate(store: store, now: checkTime, offlineThresholdSeconds: 300)

        #expect(aggregated.machines.first?.isOffline == true)
        #expect(aggregated.accounts.count == 1)
        #expect(aggregated.accounts[0].isOffline == true)
        #expect(aggregated.accounts[0].badgeText == "离线")
        #expect(aggregated.accounts[0].window(.h5)?.usedPercent == 18)
    }

    @Test("topWeeklyUsageItems picks top 3 accounts sorted by 7d usage descending")
    func topWeeklyUsageSelection() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(86400))

        func makeReport(id: String, provider: Provider, label: String, d7: Double) -> QuotaReport {
            QuotaReport(
                machineId: "mac-a",
                accountId: id,
                accountLabel: label,
                provider: provider,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .d7, used: d7, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            )
        }

        try store.ingest(reports: [
            makeReport(id: "agy-3p", provider: .agy, label: "Antigravity · 3P", d7: 0),
            makeReport(id: "agy-gemini", provider: .agy, label: "Antigravity · Gemini", d7: 34.9),
            makeReport(id: "claude-main", provider: .claude, label: "Claude Code", d7: 91.4),
            makeReport(id: "codex-main", provider: .codex, label: "Codex", d7: 37.0)
        ], receivedAt: now)

        let aggregated = try QuotaAggregator.aggregate(store: store, now: now)
        let top3 = QuotaAggregator.topWeeklyUsageItems(from: aggregated.accounts, limit: 3)

        #expect(top3.count == 3)
        #expect(top3[0].accountId == "claude-main")
        #expect(top3[0].usedPercent == 91.4)
        #expect(abs(top3[0].fillFraction - 0.914) < 0.0001)

        #expect(top3[1].accountId == "codex-main")
        #expect(top3[1].usedPercent == 37.0)
        #expect(abs(top3[1].fillFraction - 0.37) < 0.0001)

        #expect(top3[2].accountId == "agy-gemini")
        #expect(top3[2].usedPercent == 34.9)
        #expect(abs(top3[2].fillFraction - 0.349) < 0.0001)
    }

    @Test("onlyMachineId filters out remote machines, remote-only accounts, and remote reportingMachines")
    func onlyMachineIdFiltersRemoteMachinesAndSnapshots() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(3600))

        let localShared = QuotaReport(
            machineId: "mac-local",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 1.0,
            fetchedAt: ISO8601Helper.formatFractional(now.addingTimeInterval(-30)),
            source: .localTokenApi
        )

        let remoteShared = QuotaReport(
            machineId: "mac-remote",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 45, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 2.0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        let remoteOnly = QuotaReport(
            machineId: "mac-remote",
            accountId: "claude-remote-only",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 80, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 3.0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        try store.ingest(reports: [localShared, remoteShared, remoteOnly], receivedAt: now)

        let filtered = try QuotaAggregator.aggregate(store: store, now: now, onlyMachineId: "mac-local")
        #expect(filtered.machines.map(\.machineId) == ["mac-local"])
        #expect(filtered.accounts.count == 1)
        #expect(filtered.accounts[0].accountId == "claude-shared")
        #expect(filtered.accounts[0].accountLabel == "Claude Code")
        #expect(filtered.accounts[0].reportingMachines == ["mac-local"])
        #expect(filtered.accounts[0].window(.h5)?.usedPercent == 20)
    }

    @Test("Duplicate accountLabels across machines disambiguate using machineId")
    func duplicateAccountLabelsDisambiguateAcrossMachines() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(3600))

        let macA = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-aaa111",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 25, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        let macB = QuotaReport(
            machineId: "mac-b",
            accountId: "claude-bbb222",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 65, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        try store.ingest(reports: [macA, macB], receivedAt: now)
        let aggregated = try QuotaAggregator.aggregate(store: store, now: now)

        #expect(aggregated.accounts.count == 2)
        #expect(aggregated.accounts[0].accountLabel == "Claude Code · mac-a")
        #expect(aggregated.accounts[0].shortLabel == "Claude·mac-a")
        #expect(aggregated.accounts[1].accountLabel == "Claude Code · mac-b")
        #expect(aggregated.accounts[1].shortLabel == "Claude·mac-b")
    }

    @Test("Duplicate accountLabels on same and mixed machines disambiguate cleanly")
    func duplicateAccountLabelsDisambiguateSameAndMixedMachines() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(3600))

        // Same machine
        let sameStore = try SQLiteQuotaStore(databasePath: ":memory:")
        try sameStore.ingest(reports: [
            QuotaReport(
                machineId: "mac-a",
                accountId: "claude-work",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            ),
            QuotaReport(
                machineId: "mac-a",
                accountId: "claude-personal",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            )
        ], receivedAt: now)

        let sameAgg = try QuotaAggregator.aggregate(store: sameStore, now: now)
        let sameLabels = Set(sameAgg.accounts.map(\.accountLabel))
        #expect(sameLabels == Set(["Claude Code · work", "Claude Code · personal"]))

        // Mixed machines: mac-a has 2 accounts, mac-b has 1 account
        let mixedStore = try SQLiteQuotaStore(databasePath: ":memory:")
        try mixedStore.ingest(reports: [
            QuotaReport(
                machineId: "mac-a",
                accountId: "claude-work",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            ),
            QuotaReport(
                machineId: "mac-a",
                accountId: "claude-personal",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            ),
            QuotaReport(
                machineId: "mac-b",
                accountId: "claude-remote",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Max",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 30, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            )
        ], receivedAt: now)

        let mixedAgg = try QuotaAggregator.aggregate(store: mixedStore, now: now)
        let mixedLabels = Set(mixedAgg.accounts.map(\.accountLabel))
        #expect(mixedLabels == Set([
            "Claude Code · mac-a (work)",
            "Claude Code · mac-a (personal)",
            "Claude Code · mac-b"
        ]))
    }

    @Test("Redundant agy-cli error placeholder is suppressed when online healthy agy groups exist, but kept when no healthy agy exists")
    func agyCliErrorSuppressedWhenOnlineHealthyAgyGroupsExist() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(now.addingTimeInterval(3600))

        // Case 1: mac-a reports healthy agy-gemini & agy-3p, mac-b reports agy-cli error
        let storeWithHealthy = try SQLiteQuotaStore(databasePath: ":memory:")
        try storeWithHealthy.ingest(reports: [
            QuotaReport(
                machineId: "mac-a",
                accountId: "agy-gemini",
                accountLabel: "Antigravity · Gemini",
                provider: .agy,
                plan: "Antigravity",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 15, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .cliStatus
            ),
            QuotaReport(
                machineId: "mac-a",
                accountId: "agy-3p",
                accountLabel: "Antigravity · 3P",
                provider: .agy,
                plan: "Antigravity",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 35, limit: 100, unit: .ratio, resetAt: reset)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .cliStatus
            ),
            QuotaReport(
                machineId: "mac-b",
                accountId: "agy-cli",
                accountLabel: "Antigravity (agy)",
                provider: .agy,
                plan: "Antigravity",
                status: .error,
                errorMessage: "未找到 agy CLI",
                windows: [],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .cliStatus
            )
        ], receivedAt: now)

        let aggWithHealthy = try QuotaAggregator.aggregate(store: storeWithHealthy, now: now)
        #expect(aggWithHealthy.accounts.count == 2)
        #expect(Set(aggWithHealthy.accounts.map(\.accountId)) == Set(["agy-gemini", "agy-3p"]))

        // Case 2: No healthy agy anywhere -> keep agy-cli error card visible
        let storeErrorOnly = try SQLiteQuotaStore(databasePath: ":memory:")
        try storeErrorOnly.ingest(reports: [
            QuotaReport(
                machineId: "mac-b",
                accountId: "agy-cli",
                accountLabel: "Antigravity (agy)",
                provider: .agy,
                plan: "Antigravity",
                status: .error,
                errorMessage: "未找到 agy CLI",
                windows: [],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .cliStatus
            )
        ], receivedAt: now)

        let aggErrorOnly = try QuotaAggregator.aggregate(store: storeErrorOnly, now: now)
        #expect(aggErrorOnly.accounts.count == 1)
        #expect(aggErrorOnly.accounts[0].accountId == "agy-cli")
        #expect(aggErrorOnly.accounts[0].status == .error)
    }

    @Test("5h hourly breakdown computes per-hour deltas, labels, isCurrent and isFuture accurately")
    func fiveHourHourlyBreakdown() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let cycleStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 0, second: 0))!
        let resetDate = cycleStart.addingTimeInterval(5 * 3600) // 15:00
        let resetISO = ISO8601Helper.format(resetDate)

        let samples: [(offsetSec: TimeInterval, used: Double)] = [
            (10 * 60, 5.0),           // 10:10 -> hour 10: end=12
            (50 * 60, 12.0),          // 10:50
            (60 * 60 + 20 * 60, 18.0),// 11:20 -> hour 11: +20 (12 -> 32)
            (60 * 60 + 55 * 60, 32.0),// 11:55
            (120 * 60 + 30 * 60, 47.5)// 12:30 -> hour 12: +15.5 (32 -> 47.5)
        ]

        for s in samples {
            let t = cycleStart.addingTimeInterval(s.offsetSec)
            let report = QuotaReport(
                machineId: "mac-a",
                accountId: "claude-main",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: s.used, limit: 100, unit: .ratio, resetAt: resetISO)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(t),
                source: .localTokenApi
            )
            try store.ingest(reports: [report], receivedAt: t)
        }

        let now = cycleStart.addingTimeInterval(155 * 60) // 12:35
        let agg = try QuotaAggregator.aggregate(store: store, now: now)
        let h5 = try #require(agg.accounts.first?.window(.h5))

        #expect(h5.untrackedBaselinePercent == 0)
        #expect(h5.breakdown.count == 5)
        #expect(h5.breakdown.map(\.label) == ["10时", "11时", "12时", "13时", "14时"])
        #expect(h5.breakdown[0].consumedPercent == 12.0)
        #expect(h5.breakdown[1].consumedPercent == 20.0)
        #expect(h5.breakdown[2].consumedPercent == 15.5)
        #expect(h5.breakdown[2].isCurrent == true)
        #expect(h5.breakdown[3].consumedPercent == 0)
        #expect(h5.breakdown[3].isFuture == true)
        #expect(h5.breakdown[4].isFuture == true)

        let totalConsumed = h5.breakdown.reduce(0) { $0 + $1.consumedPercent }
        #expect(abs(totalConsumed - 47.5) < 0.01)
    }

    @Test("7d daily breakdown handles inactive gap days and mid-cycle tracking start")
    func sevenDayDailyBreakdownAndMidCycleBaseline() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let cal = Calendar.current
        let cycleStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 0, second: 0))!
        let resetDate = cycleStart.addingTimeInterval(7 * 86400) // Dec 17 09:00
        let resetISO = ISO8601Helper.format(resetDate)

        // Start tracking on Day 2 (Dec 11) when balance is already at 20%
        let d2Early = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 10, minute: 0))!
        let d2Late = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 21, minute: 0))!
        // Dec 12 has no samples (gap day -> 0%)
        let d4 = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!

        for (t, used) in [(d2Early, 20.0), (d2Late, 34.0), (d4, 51.0)] {
            let report = QuotaReport(
                machineId: "mac-a",
                accountId: "codex-main",
                accountLabel: "Codex",
                provider: .codex,
                plan: "Plus",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .d7, used: used, limit: 100, unit: .ratio, resetAt: resetISO)],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(t),
                source: .localTokenApi
            )
            try store.ingest(reports: [report], receivedAt: t)
        }

        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 16, minute: 0))!
        let agg = try QuotaAggregator.aggregate(store: store, now: now)
        let d7 = try #require(agg.accounts.first?.window(.d7))

        #expect(d7.untrackedBaselinePercent == 20.0)
        #expect(d7.breakdown.count == 8) // Dec 10..17
        #expect(d7.breakdown[0].label == "12/10")
        #expect(d7.breakdown[0].consumedPercent == 0)
        #expect(d7.breakdown[0].hasData == false)
        #expect(d7.breakdown[1].label == "12/11")
        #expect(d7.breakdown[1].consumedPercent == 14.0) // 34 - 20
        #expect(d7.breakdown[2].label == "12/12")
        #expect(d7.breakdown[2].consumedPercent == 0) // gap day
        #expect(d7.breakdown[3].label == "12/13")
        #expect(d7.breakdown[3].consumedPercent == 17.0) // 51 - 34
        #expect(d7.breakdown[3].isCurrent == true)
    }

    @Test("Multi-machine shared pool merges breakdown slices without double-counting")
    func multiMachineSharedPoolSliceMerge() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let cal = Calendar.current
        let cycleStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 0))!
        let resetISO = ISO8601Helper.format(cycleStart.addingTimeInterval(5 * 3600))

        let macA1 = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: resetISO)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(cycleStart.addingTimeInterval(600)),
            source: .localTokenApi
        )
        let macB1 = QuotaReport(
            machineId: "mac-b",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Max",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 24, limit: 100, unit: .ratio, resetAt: resetISO)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(cycleStart.addingTimeInterval(1800)),
            source: .localTokenApi
        )

        try store.ingest(reports: [macA1], receivedAt: cycleStart.addingTimeInterval(600))
        try store.ingest(reports: [macB1], receivedAt: cycleStart.addingTimeInterval(1800))

        let agg = try QuotaAggregator.aggregate(store: store, now: cycleStart.addingTimeInterval(2000))
        let h5 = try #require(agg.accounts.first?.window(.h5))
        #expect(h5.breakdown.first?.consumedPercent == 24)
    }

    @Test("Timeline cycles carry historical breakdown & spend and SpendSummary30d sums across machines & filters onlyMachineId")
    func timelineCycleSpendAndSummary30d() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 16, minute: 30))!
        let oldCycleEnd = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 0))!
        let oldCycleStart = oldCycleEnd.addingTimeInterval(-5 * 3600) // 05:00..10:00
        let curCycleEnd = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 18, minute: 0))!
        let curCycleStart = curCycleEnd.addingTimeInterval(-5 * 3600) // 13:00..18:00

        let hOld1 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 6, minute: 0))!.timeIntervalSince1970)
        let hOld2 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 8, minute: 0))!.timeIntervalSince1970)
        let hCur = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 0))!.timeIntervalSince1970)

        let macAOld = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 35, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(oldCycleEnd))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(oldCycleStart.addingTimeInterval(3 * 3600 + 600)),
            source: .localTokenApi
        )
        let macACur = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(curCycleEnd))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: hOld1, costUsd: 1.5, inputTokens: 1000, outputTokens: 200, cacheReadTokens: 0, cacheWriteTokens: 0),
                HourlySpendBucket(hourTs: hOld2, costUsd: 2.5, inputTokens: 2000, outputTokens: 300, cacheReadTokens: 0, cacheWriteTokens: 0),
                HourlySpendBucket(hourTs: hCur, costUsd: 3.0, inputTokens: 3000, outputTokens: 500, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )
        let macBCur = QuotaReport(
            machineId: "mac-b",
            accountId: "claude-shared",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(curCycleEnd))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: hCur, costUsd: 2.0, inputTokens: 2000, outputTokens: 400, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )
        let remoteOnlyCodex = QuotaReport(
            machineId: "mac-b",
            accountId: "codex-remote",
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(curCycleEnd))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: hCur, costUsd: 10.0, inputTokens: 10000, outputTokens: 1000, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )

        try store.ingest(reports: [macAOld], receivedAt: oldCycleStart.addingTimeInterval(3 * 3600 + 600))
        try store.ingest(reports: [macACur, macBCur, remoteOnlyCodex], receivedAt: now)

        // 1. Multi-mac combined: claude-shared spend sums mac-a (1.5+2.5+3.0=7.0) + mac-b (2.0) = 9.0, codex = 10.0 -> total 19.0
        let allAgg = try QuotaAggregator.aggregate(store: store, now: now)
        let summaryAll = try #require(allAgg.spendSummary30d)
        #expect(abs(summaryAll.totalCostUsd - 19.0) < 0.01)
        #expect(summaryAll.agents.count == 2)
        #expect(summaryAll.agents[0].accountId == "codex-remote")
        #expect(abs(summaryAll.agents[0].costUsd - 10.0) < 0.01)
        #expect(abs(summaryAll.agents[1].costUsd - 9.0) < 0.01)

        // Historical timeline cycle for claude-shared carries breakdown & spend ($4.00)
        let claudeCard = try #require(allAgg.accounts.first(where: { $0.accountId == "claude-shared" }))
        let historicalCycle = try #require(claudeCard.cycles5h.first(where: { !$0.isCurrent && $0.usedPercent == 35 }))
        #expect(abs(historicalCycle.costUsd - 4.0) < 0.01)
        #expect(historicalCycle.totalTokens == 3500)
        #expect(!historicalCycle.breakdown.isEmpty)

        // Current timeline cycle sums mac-a ($3) + mac-b ($2) = $5
        let currentCycle = try #require(claudeCard.cycles5h.first(where: { $0.isCurrent }))
        #expect(abs(currentCycle.costUsd - 5.0) < 0.01)
        #expect(curCycleStart < curCycleEnd)

        // 2. Single-machine filtered (onlyMachineId = mac-a) excludes mac-b spend & codex-remote
        let localAgg = try QuotaAggregator.aggregate(store: store, now: now, onlyMachineId: "mac-a")
        let summaryLocal = try #require(localAgg.spendSummary30d)
        #expect(abs(summaryLocal.totalCostUsd - 7.0) < 0.01)
        #expect(summaryLocal.agents.count == 1)
        #expect(summaryLocal.agents[0].accountId == "claude-shared")
    }

    @Test("Codex idle 0% rolling reset_at rows are not persisted and overlapping cycles are deduplicated")
    func codexIdleRollingResetCyclesDeduplicated() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let base = Date(timeIntervalSince1970: 1_766_048_400)
        let activeReset = base.addingTimeInterval(2 * 3600)

        // Simulate idle 0% rolling responses 15m, 30m, 45m apart
        for step in 1...3 {
            let fetched = base.addingTimeInterval(TimeInterval(-step * 900))
            let rollingReset = fetched.addingTimeInterval(5 * 3600)
            let idle = QuotaReport(
                machineId: "mac-a",
                accountId: "codex-main",
                accountLabel: "Codex",
                provider: .codex,
                plan: "Plus",
                status: .ok,
                errorMessage: nil,
                windows: [QuotaWindow(windowType: .h5, used: 0, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(rollingReset))],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(fetched),
                source: .localTokenApi
            )
            try store.ingest(reports: [idle], receivedAt: fetched)
        }
        // Only active > 0% cycle should enter quota_cycles
        #expect(try store.cycleCount() == 0)

        let active = QuotaReport(
            machineId: "mac-a",
            accountId: "codex-main",
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 13, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(activeReset))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(base),
            source: .localTokenApi
        )
        try store.ingest(reports: [active], receivedAt: base)
        #expect(try store.cycleCount() == 1)

        // Also verify QuotaAggregator.aggregate(machines:latestRows:cycles:...) deduplicates overlapping raw cycle rows
        let rawOverlappingCycles = [
            StoredCycleRow(machineId: "mac-a", accountId: "codex-main", provider: "codex", windowType: "5h", resetBucket: 1, resetAt: ISO8601Helper.format(activeReset.addingTimeInterval(-1800)), usedPercent: 0, fetchedAt: ISO8601Helper.formatFractional(base.addingTimeInterval(-1800)), source: "local_token_api"),
            StoredCycleRow(machineId: "mac-a", accountId: "codex-main", provider: "codex", windowType: "5h", resetBucket: 2, resetAt: ISO8601Helper.format(activeReset.addingTimeInterval(-900)), usedPercent: 0, fetchedAt: ISO8601Helper.formatFractional(base.addingTimeInterval(-900)), source: "local_token_api"),
            StoredCycleRow(machineId: "mac-a", accountId: "codex-main", provider: "codex", windowType: "5h", resetBucket: 3, resetAt: ISO8601Helper.format(activeReset), usedPercent: 13, fetchedAt: ISO8601Helper.formatFractional(base), source: "local_token_api")
        ]
        let latest = try store.fetchAllAccountLatest()
        let machines = try store.fetchMachines()
        let agg = QuotaAggregator.aggregate(machines: machines, latestRows: latest, cycles: rawOverlappingCycles, now: base)
        let card = try #require(agg.accounts.first)
        // Expect only current active cycle + 1 upcoming empty cycle = 2 (no 0% overlaps!)
        #expect(card.cycles5h.count == 2)
        #expect(card.cycles5h[0].isCurrent == true)
        #expect(card.cycles5h[0].usedPercent == 13)
    }

    @Test("Historical 7d cycle with spend_hourly and no quota_cycle_slices builds complete daily breakdown and drops >48h 5h cycles")
    func preInstallSpendDrivenBreakdownAndH5Cap() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 16, minute: 0))!

        // Past 7d cycle ended Dec 16 09:00 (started Dec 9 09:00), no slices recorded
        let past7dEnd = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9, minute: 0))!
        let cur7dEnd = past7dEnd.addingTimeInterval(7 * 86400)
        // Old 5h cycle from 72h ago
        let old5hEnd = now.addingTimeInterval(-72 * 3600)
        let cur5hEnd = now.addingTimeInterval(2 * 3600)

        let spendDay1 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 0))!.timeIntervalSince1970)
        let spendDay2 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!.timeIntervalSince1970)

        let pastCycleRow = StoredCycleRow(
            machineId: "mac-a",
            accountId: "claude-main",
            provider: "claude",
            windowType: "7d",
            resetBucket: WindowType.d7.resetBucket(for: past7dEnd),
            resetAt: ISO8601Helper.format(past7dEnd),
            usedPercent: 64,
            fetchedAt: ISO8601Helper.formatFractional(past7dEnd.addingTimeInterval(-300)),
            source: "local_token_api"
        )
        let old5hCycleRow = StoredCycleRow(
            machineId: "mac-a",
            accountId: "claude-main",
            provider: "claude",
            windowType: "5h",
            resetBucket: WindowType.h5.resetBucket(for: old5hEnd),
            resetAt: ISO8601Helper.format(old5hEnd),
            usedPercent: 45,
            fetchedAt: ISO8601Helper.formatFractional(old5hEnd.addingTimeInterval(-300)),
            source: "local_token_api"
        )

        let latestReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(cur5hEnd)),
                QuotaWindow(windowType: .d7, used: 22, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(cur7dEnd))
            ],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: spendDay1, costUsd: 4.5, inputTokens: 1000, outputTokens: 200, cacheReadTokens: 0, cacheWriteTokens: 0),
                HourlySpendBucket(hourTs: spendDay2, costUsd: 8.2, inputTokens: 2000, outputTokens: 300, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )
        try store.ingest(reports: [latestReport], receivedAt: now)

        let machines = try store.fetchMachines()
        let latest = try store.fetchAllAccountLatest()
        var cycles = try store.fetchCycles(since: now.addingTimeInterval(-35 * 86400))
        cycles.append(contentsOf: [pastCycleRow, old5hCycleRow])
        let spendRows = try store.fetchHourlySpend(since: now.addingTimeInterval(-35 * 86400))

        let agg = QuotaAggregator.aggregate(
            machines: machines,
            latestRows: latest,
            cycles: cycles,
            slices: [], // intentionally empty slices!
            hourlySpend: spendRows,
            now: now
        )

        let card = try #require(agg.accounts.first)
        // Old 72h 5h cycle should be dropped, keeping only current + next placeholder
        #expect(card.cycles5h.count == 2)

        // Past 7d cycle has full 8-day breakdown populated purely from spend_hourly!
        let past7dCycle = try #require(card.cycles7d.first(where: { !$0.isCurrent && $0.usedPercent == 64 }))
        #expect(past7dCycle.breakdown.count == 8)
        #expect(abs(past7dCycle.costUsd - 12.7) < 0.01)
        let dec11 = try #require(past7dCycle.breakdown.first(where: { $0.label == "12/11" }))
        #expect(abs(dec11.costUsd - 4.5) < 0.01)
        #expect(dec11.hasData == true)
        let dec13 = try #require(past7dCycle.breakdown.first(where: { $0.label == "12/13" }))
        #expect(abs(dec13.costUsd - 8.2) < 0.01)
        #expect(dec13.hasData == true)
    }
}
