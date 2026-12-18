import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("SQLiteQuotaStore Tests")
struct SQLiteQuotaStoreTests {
    @Test("Ingests reports, updates machine last_seen_at, and preserves out-of-order latest guard")
    func ingestAndOutOfOrderGuard() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let t2 = Date(timeIntervalSince1970: 1_760_000_060)

        let newerReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-pro-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(
                    windowType: .h5,
                    used: 55,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(t2.addingTimeInterval(3600))
                )
            ],
            costUsdToday: 4.5,
            fetchedAt: ISO8601Helper.formatFractional(t2),
            source: .cliStatus
        )

        let olderReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-pro-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(
                    windowType: .h5,
                    used: 20,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(t1.addingTimeInterval(3600))
                )
            ],
            costUsdToday: 1.2,
            fetchedAt: ISO8601Helper.formatFractional(t1),
            source: .cliStatus
        )

        try store.ingest(reports: [newerReport], receivedAt: t2)
        try store.ingest(reports: [olderReport], receivedAt: t2.addingTimeInterval(5))

        let machines = try store.fetchMachines()
        #expect(machines.count == 1)
        #expect(machines[0].machineId == "mac-a")

        let latestRows = try store.fetchAllAccountLatest()
        #expect(latestRows.count == 1)
        #expect(latestRows[0].report.windows.first?.used == 55)

        let snapshotCount = try store.snapshotCount()
        #expect(snapshotCount == 2)
    }

    @Test("QuotaReport JSON encodes explicit error_message null and decodes flexibly")
    func jsonContract() throws {
        let report = QuotaReport(
            machineId: "macbook-main",
            accountId: "codex-plus-main",
            accountLabel: "OpenAI Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [],
            costUsdToday: 0,
            fetchedAt: "2026-12-18T08:00:00Z",
            source: .mock
        )
        let data = try JSONEncoder().encode(report)
        let raw = String(decoding: data, as: UTF8.self)
        #expect(raw.contains("\"error_message\":null"))

        let decodedSingle = try QuotaReport.decodeFlexiblePayload(from: data)
        #expect(decodedSingle.count == 1)
        #expect(decodedSingle[0].accountId == "codex-plus-main")

        let arrayData = try JSONEncoder().encode([report])
        let decodedArray = try QuotaReport.decodeFlexiblePayload(from: arrayData)
        #expect(decodedArray.count == 1)
    }
}
