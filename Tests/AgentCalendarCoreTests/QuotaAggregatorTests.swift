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
}
