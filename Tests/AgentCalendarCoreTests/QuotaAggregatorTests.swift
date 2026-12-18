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
}
