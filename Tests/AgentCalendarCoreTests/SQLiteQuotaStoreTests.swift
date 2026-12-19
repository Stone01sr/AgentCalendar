import Foundation
import SQLite3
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

        // Same reset bucket collapses to 1 cycle row and 1 slice row with first=20, last=55
        #expect(try store.cycleCount() == 1)
        #expect(try store.cycleSliceCount() == 1)
        let slices = try store.fetchCycleSlices(since: t1.addingTimeInterval(-3600))
        #expect(slices.count == 1)
        #expect(slices[0].firstUsedPercent == 20)
        #expect(slices[0].lastUsedPercent == 55)
        #expect(slices[0].maxUsedPercent == 55)
    }

    @Test("Migrates legacy quota_snapshots table into quota_cycles and quota_cycle_slices and drops legacy table")
    func legacySnapshotMigration() throws {
        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ac-legacy-\(UUID().uuidString).db")
        defer {
            try? FileManager.default.removeItem(at: tmpDB)
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-wal")
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-shm")
        }

        // Create legacy schema directly via sqlite3 C API
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(tmpDB.path, &rawDB) == SQLITE_OK)
        let createLegacySQL = """
        CREATE TABLE quota_snapshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            fetched_at TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            received_at TEXT NOT NULL
        );
        """
        #expect(sqlite3_exec(rawDB, createLegacySQL, nil, nil, nil) == SQLITE_OK)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = ISO8601Helper.format(base.addingTimeInterval(3 * 3600))
        let r1 = QuotaReport(
            machineId: "mac-legacy",
            accountId: "claude-legacy",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 12, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(base),
            source: .localTokenApi
        )
        let r2 = QuotaReport(
            machineId: "mac-legacy",
            accountId: "claude-legacy",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 28, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(base.addingTimeInterval(300)),
            source: .localTokenApi
        )
        let encoder = JSONEncoder()
        for report in [r1, r2] {
            let json = String(decoding: try encoder.encode(report), as: UTF8.self)
            var stmt: OpaquePointer?
            let insertSQL = "INSERT INTO quota_snapshots (machine_id, account_id, provider, fetched_at, payload_json, received_at) VALUES (?, ?, ?, ?, ?, ?);"
            #expect(sqlite3_prepare_v2(rawDB, insertSQL, -1, &stmt, nil) == SQLITE_OK)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, report.machineId, -1, transient)
            sqlite3_bind_text(stmt, 2, report.accountId, -1, transient)
            sqlite3_bind_text(stmt, 3, report.provider.rawValue, -1, transient)
            sqlite3_bind_text(stmt, 4, report.fetchedAt, -1, transient)
            sqlite3_bind_text(stmt, 5, json, -1, transient)
            sqlite3_bind_text(stmt, 6, report.fetchedAt, -1, transient)
            #expect(sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }
        sqlite3_close(rawDB)

        // Open with SQLiteQuotaStore -> triggers migration & drops legacy table
        let store = try SQLiteQuotaStore(databasePath: tmpDB.path)
        #expect(try store.cycleCount() == 1)
        #expect(try store.cycleSliceCount() == 1)
        let cycles = try store.fetchCycles(since: base.addingTimeInterval(-3600))
        #expect(cycles.first?.usedPercent == 28)
        let slices = try store.fetchCycleSlices(since: base.addingTimeInterval(-3600))
        #expect(slices.first?.firstUsedPercent == 12)
        #expect(slices.first?.lastUsedPercent == 28)

        // Verify legacy table was dropped
        var checkDB: OpaquePointer?
        #expect(sqlite3_open(tmpDB.path, &checkDB) == SQLITE_OK)
        defer { sqlite3_close(checkDB) }
        var checkStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(checkDB, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='quota_snapshots';", -1, &checkStmt, nil) == SQLITE_OK)
        #expect(sqlite3_step(checkStmt) == SQLITE_DONE)
        sqlite3_finalize(checkStmt)
    }

    @Test("Pruning removes expired cycles and slices while preserving active ones")
    func pruneOldCyclesAndSlices() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let oldTime = Date(timeIntervalSince1970: 1_750_000_000)
        let newTime = oldTime.addingTimeInterval(45 * 86400)

        let oldReport = QuotaReport(
            machineId: "mac-a",
            accountId: "codex-a",
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 40, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(oldTime.addingTimeInterval(3600)))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(oldTime),
            source: .localTokenApi
        )
        let newReport = QuotaReport(
            machineId: "mac-a",
            accountId: "codex-a",
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 15, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(newTime.addingTimeInterval(3600)))],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(newTime),
            source: .localTokenApi
        )

        try store.ingest(reports: [oldReport], receivedAt: oldTime)
        try store.ingest(reports: [newReport], receivedAt: newTime)
        try store.pruneOldSnapshots(olderThan: newTime.addingTimeInterval(-30 * 86400))

        #expect(try store.cycleCount() == 1)
        #expect(try store.cycleSliceCount() == 1)
        let remaining = try store.fetchCycles(since: oldTime.addingTimeInterval(-86400))
        #expect(remaining.count == 1)
        #expect(remaining[0].usedPercent == 15)
    }

    @Test("Ingest preserves historical cycles, slices, and hourly spend across reopens without auto-pruning")
    func ingestDoesNotAutoPruneHistoricalData() throws {
        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ac-no-autoprune-\(UUID().uuidString).db")
        defer {
            try? FileManager.default.removeItem(at: tmpDB)
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-wal")
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-shm")
        }

        let oldTime = Date(timeIntervalSince1970: 1_750_000_000)
        let newTime = oldTime.addingTimeInterval(60 * 86400)
        let oldHourTs = Int64(floor(oldTime.timeIntervalSince1970 / 3600.0) * 3600.0)
        let newHourTs = Int64(floor(newTime.timeIntervalSince1970 / 3600.0) * 3600.0)

        let oldReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(windowType: .h5, used: 35, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(oldTime.addingTimeInterval(3600))),
                QuotaWindow(windowType: .d7, used: 25, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(oldTime.addingTimeInterval(3 * 86400)))
            ],
            costUsdToday: 1.25,
            fetchedAt: ISO8601Helper.formatFractional(oldTime),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: oldHourTs, costUsd: 1.25, inputTokens: 1000, outputTokens: 200, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )

        do {
            let store1 = try SQLiteQuotaStore(databasePath: tmpDB.path)
            try store1.ingest(reports: [oldReport], receivedAt: oldTime)
        }

        let newReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(windowType: .h5, used: 15, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(newTime.addingTimeInterval(3600))),
                QuotaWindow(windowType: .d7, used: 10, limit: 100, unit: .ratio, resetAt: ISO8601Helper.format(newTime.addingTimeInterval(3 * 86400)))
            ],
            costUsdToday: 2.5,
            fetchedAt: ISO8601Helper.formatFractional(newTime),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: newHourTs, costUsd: 2.5, inputTokens: 2000, outputTokens: 400, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )

        let store2 = try SQLiteQuotaStore(databasePath: tmpDB.path)
        try store2.ingest(reports: [newReport], receivedAt: newTime)

        #expect(try store2.cycleCount() == 4)
        #expect(try store2.cycleSliceCount() == 4)
        #expect(try store2.spendHourlyCount() == 2)
        #expect(try store2.fetchCycles(since: oldTime.addingTimeInterval(-3600)).count == 4)
        #expect(try store2.fetchCycleSlices(since: oldTime.addingTimeInterval(-3600)).count == 4)
        #expect(try store2.fetchHourlySpend(since: oldTime.addingTimeInterval(-3600)).count == 2)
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

    @Test("Ingesting healthy agy groups purges older agy-cli error rows for that machine only")
    func ingestingHealthyAgyGroupsPurgesStaleAgyCliForSameMachine() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t2.addingTimeInterval(60)
        let reset = ISO8601Helper.format(t1.addingTimeInterval(3600))

        let macAErr = QuotaReport(
            machineId: "mac-a",
            accountId: "agy-cli",
            accountLabel: "Antigravity (agy)",
            provider: .agy,
            plan: "Antigravity",
            status: .error,
            errorMessage: "temporary timeout",
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(t1),
            source: .cliStatus
        )
        let macBErr = QuotaReport(
            machineId: "mac-b",
            accountId: "agy-cli",
            accountLabel: "Antigravity (agy)",
            provider: .agy,
            plan: "Antigravity",
            status: .error,
            errorMessage: "agy not installed",
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(t1),
            source: .cliStatus
        )
        try store.ingest(reports: [macAErr, macBErr], receivedAt: t1)

        let macAGemini = QuotaReport(
            machineId: "mac-a",
            accountId: "agy-gemini",
            accountLabel: "Antigravity · Gemini",
            provider: .agy,
            plan: "Antigravity",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 10, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(t2),
            source: .cliStatus
        )
        let macA3p = QuotaReport(
            machineId: "mac-a",
            accountId: "agy-3p",
            accountLabel: "Antigravity · 3P",
            provider: .agy,
            plan: "Antigravity",
            status: .ok,
            errorMessage: nil,
            windows: [QuotaWindow(windowType: .h5, used: 20, limit: 100, unit: .ratio, resetAt: reset)],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(t2),
            source: .cliStatus
        )
        try store.ingest(reports: [macAGemini, macA3p], receivedAt: t2)

        let rowsAfterRecovery = try store.fetchAllAccountLatest()
        let macAAccounts = Set(rowsAfterRecovery.filter { $0.machineId == "mac-a" }.map(\.accountId))
        let macBAccounts = Set(rowsAfterRecovery.filter { $0.machineId == "mac-b" }.map(\.accountId))
        #expect(macAAccounts == Set(["agy-gemini", "agy-3p"]))
        #expect(macBAccounts == Set(["agy-cli"]))

        // Out-of-order guard: newer agy-cli at t3 must survive an older healthy report at t2
        let macANewerErr = QuotaReport(
            machineId: "mac-a",
            accountId: "agy-cli",
            accountLabel: "Antigravity (agy)",
            provider: .agy,
            plan: "Antigravity",
            status: .error,
            errorMessage: "newer failure",
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(t3),
            source: .cliStatus
        )
        try store.ingest(reports: [macANewerErr], receivedAt: t3)
        try store.ingest(reports: [macAGemini], receivedAt: t3.addingTimeInterval(5))

        let rowsAfterOutOfOrder = try store.fetchAllAccountLatest()
        let macAAfterOutOfOrder = Set(rowsAfterOutOfOrder.filter { $0.machineId == "mac-a" }.map(\.accountId))
        #expect(macAAfterOutOfOrder.contains("agy-cli"))
    }

    @Test("Stores, queries, prunes, and purges hourly spend rows cleanly")
    func spendHourlyStorageLifecycle() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let tNow = Date(timeIntervalSince1970: 1_766_048_400) // aligned hour
        let h1 = Int64(tNow.timeIntervalSince1970) - 3600
        let h2 = Int64(tNow.timeIntervalSince1970)

        let realReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [],
            costUsdToday: 1.5,
            fetchedAt: ISO8601Helper.formatFractional(tNow),
            source: .localTokenApi,
            hourlySpend: [
                HourlySpendBucket(hourTs: h1, costUsd: 0.5, inputTokens: 1000, outputTokens: 200, cacheReadTokens: 0, cacheWriteTokens: 0),
                HourlySpendBucket(hourTs: h2, costUsd: 1.0, inputTokens: 2000, outputTokens: 400, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )
        let mockReport = QuotaReport(
            machineId: "mac-a",
            accountId: "codex-mock",
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [],
            costUsdToday: 2.0,
            fetchedAt: ISO8601Helper.formatFractional(tNow),
            source: .mock,
            hourlySpend: [
                HourlySpendBucket(hourTs: h2, costUsd: 2.0, inputTokens: 4000, outputTokens: 800, cacheReadTokens: 0, cacheWriteTokens: 0)
            ]
        )

        try store.ingest(reports: [realReport, mockReport], receivedAt: tNow)
        #expect(try store.spendHourlyCount() == 3)

        try store.purgeMockData()
        #expect(try store.spendHourlyCount() == 2)

        let fetched = try store.fetchHourlySpend(since: tNow.addingTimeInterval(-7200))
        #expect(fetched.count == 2)
        #expect(abs(fetched.reduce(0) { $0 + $1.costUsd } - 1.5) < 0.0001)

        try store.pruneOldSnapshots(olderThan: tNow)
        let afterPrune = try store.fetchHourlySpend(since: tNow.addingTimeInterval(-7200))
        #expect(afterPrune.count == 1)
        #expect(afterPrune[0].hourTs == h2)
    }

    @Test("ISO8601Helper round-trips standard and fractional timestamps accurately")
    func iso8601HelperRoundTrip() {
        let base = Date(timeIntervalSince1970: 1_766_048_400.125)
        let stdStr = ISO8601Helper.format(base)
        let fracStr = ISO8601Helper.formatFractional(base)

        #expect(ISO8601Helper.parse(stdStr) != nil)
        let parsedFrac = ISO8601Helper.parse(fracStr)
        #expect(parsedFrac != nil)
        #expect(abs((parsedFrac?.timeIntervalSince1970 ?? 0) - base.timeIntervalSince1970) < 0.01)
        #expect(ISO8601Helper.parse("") == nil)
    }
}
