import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteStoreError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case executeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .executeFailed(let msg): return "SQLite execute failed: \(msg)"
        }
    }
}

public struct StoredMachineRow: Sendable, Equatable {
    public let machineId: String
    public let firstSeenAt: String
    public let lastSeenAt: String
}

public struct StoredLatestRow: Sendable, Equatable {
    public let machineId: String
    public let accountId: String
    public let provider: String
    public let fetchedAt: String
    public let status: String
    public let report: QuotaReport
}

public struct StoredCycleRow: Sendable, Equatable {
    public let machineId: String
    public let accountId: String
    public let provider: String
    public let windowType: String
    public let resetBucket: Int64
    public let resetAt: String
    public let usedPercent: Double
    public let fetchedAt: String
    public let source: String
}

public struct StoredCycleSliceRow: Sendable, Equatable {
    public let machineId: String
    public let accountId: String
    public let provider: String
    public let windowType: String
    public let resetBucket: Int64
    public let sliceStartTs: Int64
    public let resetAt: String
    public let firstUsedPercent: Double
    public let firstFetchedAt: String
    public let lastUsedPercent: Double
    public let lastFetchedAt: String
    public let maxUsedPercent: Double
    public let source: String
}

public struct StoredHourlySpendRow: Sendable, Equatable {
    public let machineId: String
    public let accountId: String
    public let provider: String
    public let hourTs: Int64
    public let costUsd: Double
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheWriteTokens: Int64
    public let source: String

    public var totalTokens: Int64 {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }
}

/// Thread-safe SQLite WAL storage for `machines`, `account_latest`, `quota_cycles`, `quota_cycle_slices`, and `spend_hourly`.
public final class SQLiteQuotaStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(databasePath: String) throws {
        if databasePath != ":memory:" {
            let url = URL(fileURLWithPath: databasePath)
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databasePath, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close(handle) }
            throw SQLiteStoreError.openFailed(msg)
        }
        self.db = opened

        do {
            try executeRaw("PRAGMA journal_mode=WAL;")
            try executeRaw("PRAGMA synchronous=NORMAL;")
            try executeRaw("PRAGMA busy_timeout=5000;")
            try createSchema()
            try migrateLegacySnapshotsIfNeeded()
            try lock.withLock {
                try executeRaw("DELETE FROM quota_cycles WHERE used_percent <= 0;")
            }
        } catch {
            sqlite3_close(opened)
            self.db = nil
            throw error
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func createSchema() throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS machines (
            machine_id TEXT PRIMARY KEY,
            first_seen_at TEXT NOT NULL,
            last_seen_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS account_latest (
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            fetched_at TEXT NOT NULL,
            status TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            PRIMARY KEY (machine_id, account_id, provider)
        );

        CREATE TABLE IF NOT EXISTS quota_cycles (
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            window_type TEXT NOT NULL,
            reset_bucket INTEGER NOT NULL,
            reset_at TEXT NOT NULL,
            used_percent REAL NOT NULL,
            fetched_at TEXT NOT NULL,
            source TEXT NOT NULL,
            PRIMARY KEY (machine_id, account_id, provider, window_type, reset_bucket)
        );

        CREATE INDEX IF NOT EXISTS idx_cycles_fetched_at
            ON quota_cycles (fetched_at);

        CREATE TABLE IF NOT EXISTS quota_cycle_slices (
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            window_type TEXT NOT NULL,
            reset_bucket INTEGER NOT NULL,
            slice_start_ts INTEGER NOT NULL,
            reset_at TEXT NOT NULL,
            first_used_percent REAL NOT NULL,
            first_fetched_at TEXT NOT NULL,
            last_used_percent REAL NOT NULL,
            last_fetched_at TEXT NOT NULL,
            max_used_percent REAL NOT NULL,
            source TEXT NOT NULL,
            PRIMARY KEY (machine_id, account_id, provider, window_type, reset_bucket, slice_start_ts)
        );

        CREATE INDEX IF NOT EXISTS idx_cycle_slices_fetched_at
            ON quota_cycle_slices (last_fetched_at);

        CREATE TABLE IF NOT EXISTS spend_hourly (
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            hour_ts INTEGER NOT NULL,
            cost_usd REAL NOT NULL,
            input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            cache_read_tokens INTEGER NOT NULL,
            cache_write_tokens INTEGER NOT NULL,
            source TEXT NOT NULL,
            PRIMARY KEY (machine_id, account_id, provider, hour_ts)
        );

        CREATE INDEX IF NOT EXISTS idx_spend_hourly_hour_ts
            ON spend_hourly (hour_ts);
        """
        try executeRaw(schemaSQL)
    }

    private func migrateLegacySnapshotsIfNeeded() throws {
        try lock.withLock {
            let existsStmt = try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='quota_snapshots' LIMIT 1;")
            let hasLegacyTable = sqlite3_step(existsStmt) == SQLITE_ROW
            sqlite3_finalize(existsStmt)
            guard hasLegacyTable else { return }

            let cycleCountVal = try queryCountUnlocked(table: "quota_cycles")
            if cycleCountVal == 0 {
                let legacyCount = try queryCountUnlocked(table: "quota_snapshots")
                if legacyCount > 0 {
                    let selectSQL: String
                    let cutoffISO: String?
                    if legacyCount <= 5000 {
                        selectSQL = "SELECT fetched_at, received_at, payload_json FROM quota_snapshots ORDER BY fetched_at ASC, id ASC;"
                        cutoffISO = nil
                    } else {
                        selectSQL = "SELECT fetched_at, received_at, payload_json FROM quota_snapshots WHERE fetched_at >= ? ORDER BY fetched_at ASC, id ASC;"
                        cutoffISO = ISO8601Helper.formatFractional(Date().addingTimeInterval(-35 * 86400))
                    }

                    let selectStmt = try prepare(selectSQL)
                    defer { sqlite3_finalize(selectStmt) }
                    if let cutoffISO {
                        bindText(selectStmt, index: 1, value: cutoffISO)
                    }

                    var migratedItems: [(report: QuotaReport, fetchedAt: String, receivedAt: Date)] = []
                    while true {
                        let rc = sqlite3_step(selectStmt)
                        if rc == SQLITE_ROW {
                            let fetchedAt = columnText(selectStmt, index: 0)
                            let receivedAtStr = columnText(selectStmt, index: 1)
                            let json = columnText(selectStmt, index: 2)
                            if let data = json.data(using: .utf8),
                               let report = try? decoder.decode(QuotaReport.self, from: data) {
                                let receivedDate = ISO8601Helper.parse(receivedAtStr)
                                    ?? ISO8601Helper.parse(fetchedAt)
                                    ?? Date()
                                migratedItems.append((report, fetchedAt, receivedDate))
                            }
                        } else if rc == SQLITE_DONE {
                            break
                        } else {
                            throw SQLiteStoreError.executeFailed(lastErrorMessage())
                        }
                    }

                    if !migratedItems.isEmpty {
                        try executeRaw("BEGIN IMMEDIATE;")
                        do {
                            let cycleStmt = try prepare(Self.upsertCycleSQL)
                            defer { sqlite3_finalize(cycleStmt) }
                            let sliceStmt = try prepare(Self.upsertSliceSQL)
                            defer { sqlite3_finalize(sliceStmt) }

                            for item in migratedItems {
                                let normalizedFetched = ISO8601Helper.parse(item.fetchedAt)
                                    .map { ISO8601Helper.formatFractional($0) }
                                    ?? item.fetchedAt
                                try upsertCyclesAndSlices(
                                    report: item.report,
                                    normalizedFetchedAt: normalizedFetched,
                                    fallbackDate: item.receivedAt,
                                    cycleStmt: cycleStmt,
                                    sliceStmt: sliceStmt
                                )
                            }
                            try executeRaw("COMMIT;")
                        } catch {
                            try? executeRaw("ROLLBACK;")
                            throw error
                        }
                    }
                }
            }

            try executeRaw("DROP TABLE IF EXISTS quota_snapshots;")
        }
    }

    public func ingest(
        reports: [QuotaReport],
        receivedAt: Date = Date(),
        updateMachineLastSeen: Bool = true
    ) throws {
        guard !reports.isEmpty else { return }
        let receivedISO = ISO8601Helper.formatFractional(receivedAt)

        try lock.withLock {
            try executeRaw("BEGIN IMMEDIATE;")
            do {
                let upsertMachineSQL = """
                INSERT INTO machines (machine_id, first_seen_at, last_seen_at)
                VALUES (?, ?, ?)
                ON CONFLICT(machine_id) DO UPDATE SET
                    last_seen_at = CASE
                        WHEN excluded.last_seen_at > machines.last_seen_at THEN excluded.last_seen_at
                        ELSE machines.last_seen_at
                    END;
                """

                let upsertLatestSQL = """
                INSERT INTO account_latest (machine_id, account_id, provider, fetched_at, status, payload_json, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(machine_id, account_id, provider) DO UPDATE SET
                    fetched_at = excluded.fetched_at,
                    status = excluded.status,
                    payload_json = excluded.payload_json,
                    updated_at = excluded.updated_at
                WHERE excluded.fetched_at >= account_latest.fetched_at;
                """

                let machineStmt = try prepare(upsertMachineSQL)
                defer { sqlite3_finalize(machineStmt) }

                let latestStmt = try prepare(upsertLatestSQL)
                defer { sqlite3_finalize(latestStmt) }

                let cycleStmt = try prepare(Self.upsertCycleSQL)
                defer { sqlite3_finalize(cycleStmt) }

                let sliceStmt = try prepare(Self.upsertSliceSQL)
                defer { sqlite3_finalize(sliceStmt) }

                let spendStmt = try prepare(Self.upsertHourlySpendSQL)
                defer { sqlite3_finalize(spendStmt) }

                var recoveredAgyFetchedAtByMachine: [String: String] = [:]

                for report in reports {
                    let payloadData = try encoder.encode(report)
                    let payloadJSON = String(decoding: payloadData, as: UTF8.self)
                    let normalizedFetchedAt = ISO8601Helper.parse(report.fetchedAt)
                        .map { ISO8601Helper.formatFractional($0) }
                        ?? report.fetchedAt

                    if report.provider == .agy && report.accountId != "agy-cli" && report.status == .ok {
                        if let existing = recoveredAgyFetchedAtByMachine[report.machineId] {
                            if normalizedFetchedAt > existing {
                                recoveredAgyFetchedAtByMachine[report.machineId] = normalizedFetchedAt
                            }
                        } else {
                            recoveredAgyFetchedAtByMachine[report.machineId] = normalizedFetchedAt
                        }
                    }

                    if updateMachineLastSeen {
                        sqlite3_reset(machineStmt)
                        sqlite3_clear_bindings(machineStmt)
                        bindText(machineStmt, index: 1, value: report.machineId)
                        bindText(machineStmt, index: 2, value: receivedISO)
                        bindText(machineStmt, index: 3, value: receivedISO)
                        try stepDone(machineStmt)
                    }

                    sqlite3_reset(latestStmt)
                    sqlite3_clear_bindings(latestStmt)
                    bindText(latestStmt, index: 1, value: report.machineId)
                    bindText(latestStmt, index: 2, value: report.accountId)
                    bindText(latestStmt, index: 3, value: report.provider.rawValue)
                    bindText(latestStmt, index: 4, value: normalizedFetchedAt)
                    bindText(latestStmt, index: 5, value: report.status.rawValue)
                    bindText(latestStmt, index: 6, value: payloadJSON)
                    bindText(latestStmt, index: 7, value: receivedISO)
                    try stepDone(latestStmt)

                    try upsertCyclesAndSlices(
                        report: report,
                        normalizedFetchedAt: normalizedFetchedAt,
                        fallbackDate: receivedAt,
                        cycleStmt: cycleStmt,
                        sliceStmt: sliceStmt
                    )

                    try upsertHourlySpend(
                        report: report,
                        spendStmt: spendStmt
                    )
                }

                if !recoveredAgyFetchedAtByMachine.isEmpty {
                    let deleteAgyCliSQL = """
                    DELETE FROM account_latest
                    WHERE machine_id = ? AND provider = 'agy' AND account_id = 'agy-cli' AND fetched_at <= ?;
                    """
                    let deleteAgyCliStmt = try prepare(deleteAgyCliSQL)
                    defer { sqlite3_finalize(deleteAgyCliStmt) }

                    for (machineId, maxFetchedAt) in recoveredAgyFetchedAtByMachine {
                        sqlite3_reset(deleteAgyCliStmt)
                        sqlite3_clear_bindings(deleteAgyCliStmt)
                        bindText(deleteAgyCliStmt, index: 1, value: machineId)
                        bindText(deleteAgyCliStmt, index: 2, value: maxFetchedAt)
                        try stepDone(deleteAgyCliStmt)
                    }
                }

                try executeRaw("COMMIT;")
            } catch {
                try? executeRaw("ROLLBACK;")
                throw error
            }
        }
    }

    private static let upsertCycleSQL = """
    INSERT INTO quota_cycles (
        machine_id, account_id, provider, window_type, reset_bucket, reset_at, used_percent, fetched_at, source
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(machine_id, account_id, provider, window_type, reset_bucket) DO UPDATE SET
        reset_at = excluded.reset_at,
        used_percent = excluded.used_percent,
        fetched_at = excluded.fetched_at,
        source = excluded.source
    WHERE excluded.fetched_at >= quota_cycles.fetched_at;
    """

    private static let upsertSliceSQL = """
    INSERT INTO quota_cycle_slices (
        machine_id, account_id, provider, window_type, reset_bucket, slice_start_ts,
        reset_at, first_used_percent, first_fetched_at, last_used_percent, last_fetched_at, max_used_percent, source
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(machine_id, account_id, provider, window_type, reset_bucket, slice_start_ts) DO UPDATE SET
        reset_at = CASE
            WHEN excluded.last_fetched_at >= quota_cycle_slices.last_fetched_at THEN excluded.reset_at
            ELSE quota_cycle_slices.reset_at
        END,
        first_used_percent = CASE
            WHEN excluded.first_fetched_at < quota_cycle_slices.first_fetched_at THEN excluded.first_used_percent
            ELSE quota_cycle_slices.first_used_percent
        END,
        first_fetched_at = CASE
            WHEN excluded.first_fetched_at < quota_cycle_slices.first_fetched_at THEN excluded.first_fetched_at
            ELSE quota_cycle_slices.first_fetched_at
        END,
        last_used_percent = CASE
            WHEN excluded.last_fetched_at >= quota_cycle_slices.last_fetched_at THEN excluded.last_used_percent
            ELSE quota_cycle_slices.last_used_percent
        END,
        last_fetched_at = CASE
            WHEN excluded.last_fetched_at >= quota_cycle_slices.last_fetched_at THEN excluded.last_fetched_at
            ELSE quota_cycle_slices.last_fetched_at
        END,
        max_used_percent = MAX(quota_cycle_slices.max_used_percent, excluded.max_used_percent),
        source = CASE
            WHEN excluded.last_fetched_at >= quota_cycle_slices.last_fetched_at THEN excluded.source
            ELSE quota_cycle_slices.source
        END;
    """

    private static let upsertHourlySpendSQL = """
    INSERT INTO spend_hourly (
        machine_id, account_id, provider, hour_ts, cost_usd, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, source
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(machine_id, account_id, provider, hour_ts) DO UPDATE SET
        cost_usd = excluded.cost_usd,
        input_tokens = excluded.input_tokens,
        output_tokens = excluded.output_tokens,
        cache_read_tokens = excluded.cache_read_tokens,
        cache_write_tokens = excluded.cache_write_tokens,
        source = excluded.source;
    """

    private func upsertHourlySpend(
        report: QuotaReport,
        spendStmt: OpaquePointer?
    ) throws {
        guard !report.hourlySpend.isEmpty else { return }
        for bucket in report.hourlySpend {
            sqlite3_reset(spendStmt)
            sqlite3_clear_bindings(spendStmt)
            bindText(spendStmt, index: 1, value: report.machineId)
            bindText(spendStmt, index: 2, value: report.accountId)
            bindText(spendStmt, index: 3, value: report.provider.rawValue)
            bindInt64(spendStmt, index: 4, value: bucket.hourTs)
            bindDouble(spendStmt, index: 5, value: bucket.costUsd)
            bindInt64(spendStmt, index: 6, value: bucket.inputTokens)
            bindInt64(spendStmt, index: 7, value: bucket.outputTokens)
            bindInt64(spendStmt, index: 8, value: bucket.cacheReadTokens)
            bindInt64(spendStmt, index: 9, value: bucket.cacheWriteTokens)
            bindText(spendStmt, index: 10, value: report.source.rawValue)
            try stepDone(spendStmt)
        }
    }

    private func upsertCyclesAndSlices(
        report: QuotaReport,
        normalizedFetchedAt: String,
        fallbackDate: Date,
        cycleStmt: OpaquePointer?,
        sliceStmt: OpaquePointer?
    ) throws {
        let sampleDate = ISO8601Helper.parse(normalizedFetchedAt) ?? fallbackDate
        let calendar = Calendar.current

        for win in report.windows {
            guard let resetDate = win.resetDate else { continue }
            let resetBucket = win.windowType.resetBucket(for: resetDate)
            let normalizedResetAt = ISO8601Helper.format(resetDate)
            let usedPct = win.usagePercent

            // Idle 0% windows often carry a rolling `now + 5h` placeholder reset_at;
            // keep them in `account_latest` only so they don't clutter historical `quota_cycles`.
            if usedPct > 0 {
                sqlite3_reset(cycleStmt)
                sqlite3_clear_bindings(cycleStmt)
                bindText(cycleStmt, index: 1, value: report.machineId)
                bindText(cycleStmt, index: 2, value: report.accountId)
                bindText(cycleStmt, index: 3, value: report.provider.rawValue)
                bindText(cycleStmt, index: 4, value: win.windowType.rawValue)
                bindInt64(cycleStmt, index: 5, value: resetBucket)
                bindText(cycleStmt, index: 6, value: normalizedResetAt)
                bindDouble(cycleStmt, index: 7, value: usedPct)
                bindText(cycleStmt, index: 8, value: normalizedFetchedAt)
                bindText(cycleStmt, index: 9, value: report.source.rawValue)
                try stepDone(cycleStmt)
            }

            guard win.windowType.supportsBreakdownSlices else { continue }
            let cycleStart = resetDate.addingTimeInterval(-win.windowType.durationSeconds)
            guard sampleDate >= cycleStart.addingTimeInterval(-3600),
                  sampleDate <= resetDate.addingTimeInterval(3600),
                  let sliceStartDate = win.windowType.sliceStartDate(for: sampleDate, calendar: calendar) else {
                continue
            }

            let sliceStartTs = Int64(sliceStartDate.timeIntervalSince1970)
            sqlite3_reset(sliceStmt)
            sqlite3_clear_bindings(sliceStmt)
            bindText(sliceStmt, index: 1, value: report.machineId)
            bindText(sliceStmt, index: 2, value: report.accountId)
            bindText(sliceStmt, index: 3, value: report.provider.rawValue)
            bindText(sliceStmt, index: 4, value: win.windowType.rawValue)
            bindInt64(sliceStmt, index: 5, value: resetBucket)
            bindInt64(sliceStmt, index: 6, value: sliceStartTs)
            bindText(sliceStmt, index: 7, value: normalizedResetAt)
            bindDouble(sliceStmt, index: 8, value: usedPct)
            bindText(sliceStmt, index: 9, value: normalizedFetchedAt)
            bindDouble(sliceStmt, index: 10, value: usedPct)
            bindText(sliceStmt, index: 11, value: normalizedFetchedAt)
            bindDouble(sliceStmt, index: 12, value: usedPct)
            bindText(sliceStmt, index: 13, value: report.source.rawValue)
            try stepDone(sliceStmt)
        }
    }

    public func fetchMachines() throws -> [StoredMachineRow] {
        try lock.withLock {
            let sql = "SELECT machine_id, first_seen_at, last_seen_at FROM machines ORDER BY machine_id ASC;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            var rows: [StoredMachineRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let machineId = columnText(stmt, index: 0)
                    let firstSeen = columnText(stmt, index: 1)
                    let lastSeen = columnText(stmt, index: 2)
                    rows.append(StoredMachineRow(machineId: machineId, firstSeenAt: firstSeen, lastSeenAt: lastSeen))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteStoreError.executeFailed(lastErrorMessage())
                }
            }
            return rows
        }
    }

    public func fetchAllAccountLatest() throws -> [StoredLatestRow] {
        try lock.withLock {
            let sql = "SELECT machine_id, account_id, provider, fetched_at, status, payload_json FROM account_latest;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            var rows: [StoredLatestRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let machineId = columnText(stmt, index: 0)
                    let accountId = columnText(stmt, index: 1)
                    let provider = columnText(stmt, index: 2)
                    let fetchedAt = columnText(stmt, index: 3)
                    let status = columnText(stmt, index: 4)
                    let json = columnText(stmt, index: 5)
                    if let data = json.data(using: .utf8),
                       let report = try? decoder.decode(QuotaReport.self, from: data) {
                        rows.append(StoredLatestRow(
                            machineId: machineId,
                            accountId: accountId,
                            provider: provider,
                            fetchedAt: fetchedAt,
                            status: status,
                            report: report
                        ))
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteStoreError.executeFailed(lastErrorMessage())
                }
            }
            return rows
        }
    }

    public func fetchCycles(since: Date) throws -> [StoredCycleRow] {
        let sinceISO = ISO8601Helper.formatFractional(since)
        return try lock.withLock {
            let sql = """
            SELECT machine_id, account_id, provider, window_type, reset_bucket, reset_at, used_percent, fetched_at, source
            FROM quota_cycles
            WHERE fetched_at >= ?
            ORDER BY fetched_at ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sinceISO)

            var rows: [StoredCycleRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    rows.append(StoredCycleRow(
                        machineId: columnText(stmt, index: 0),
                        accountId: columnText(stmt, index: 1),
                        provider: columnText(stmt, index: 2),
                        windowType: columnText(stmt, index: 3),
                        resetBucket: sqlite3_column_int64(stmt, 4),
                        resetAt: columnText(stmt, index: 5),
                        usedPercent: sqlite3_column_double(stmt, 6),
                        fetchedAt: columnText(stmt, index: 7),
                        source: columnText(stmt, index: 8)
                    ))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteStoreError.executeFailed(lastErrorMessage())
                }
            }
            return rows
        }
    }

    public func fetchCycleSlices(since: Date) throws -> [StoredCycleSliceRow] {
        let sinceISO = ISO8601Helper.formatFractional(since)
        return try lock.withLock {
            let sql = """
            SELECT machine_id, account_id, provider, window_type, reset_bucket, slice_start_ts,
                   reset_at, first_used_percent, first_fetched_at, last_used_percent, last_fetched_at, max_used_percent, source
            FROM quota_cycle_slices
            WHERE last_fetched_at >= ?
            ORDER BY slice_start_ts ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sinceISO)

            var rows: [StoredCycleSliceRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    rows.append(StoredCycleSliceRow(
                        machineId: columnText(stmt, index: 0),
                        accountId: columnText(stmt, index: 1),
                        provider: columnText(stmt, index: 2),
                        windowType: columnText(stmt, index: 3),
                        resetBucket: sqlite3_column_int64(stmt, 4),
                        sliceStartTs: sqlite3_column_int64(stmt, 5),
                        resetAt: columnText(stmt, index: 6),
                        firstUsedPercent: sqlite3_column_double(stmt, 7),
                        firstFetchedAt: columnText(stmt, index: 8),
                        lastUsedPercent: sqlite3_column_double(stmt, 9),
                        lastFetchedAt: columnText(stmt, index: 10),
                        maxUsedPercent: sqlite3_column_double(stmt, 11),
                        source: columnText(stmt, index: 12)
                    ))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteStoreError.executeFailed(lastErrorMessage())
                }
            }
            return rows
        }
    }

    public func cycleCount() throws -> Int {
        try lock.withLock {
            try queryCountUnlocked(table: "quota_cycles")
        }
    }

    public func cycleSliceCount() throws -> Int {
        try lock.withLock {
            try queryCountUnlocked(table: "quota_cycle_slices")
        }
    }

    public func fetchHourlySpend(since: Date) throws -> [StoredHourlySpendRow] {
        let minHourTs = Int64(floor(since.timeIntervalSince1970 / 3600.0) * 3600.0)
        return try lock.withLock {
            let sql = """
            SELECT machine_id, account_id, provider, hour_ts, cost_usd, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, source
            FROM spend_hourly
            WHERE hour_ts >= ?
            ORDER BY hour_ts ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindInt64(stmt, index: 1, value: minHourTs)

            var rows: [StoredHourlySpendRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    rows.append(StoredHourlySpendRow(
                        machineId: columnText(stmt, index: 0),
                        accountId: columnText(stmt, index: 1),
                        provider: columnText(stmt, index: 2),
                        hourTs: sqlite3_column_int64(stmt, 3),
                        costUsd: sqlite3_column_double(stmt, 4),
                        inputTokens: sqlite3_column_int64(stmt, 5),
                        outputTokens: sqlite3_column_int64(stmt, 6),
                        cacheReadTokens: sqlite3_column_int64(stmt, 7),
                        cacheWriteTokens: sqlite3_column_int64(stmt, 8),
                        source: columnText(stmt, index: 9)
                    ))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteStoreError.executeFailed(lastErrorMessage())
                }
            }
            return rows
        }
    }

    public func spendHourlyCount() throws -> Int {
        try lock.withLock {
            try queryCountUnlocked(table: "spend_hourly")
        }
    }

    public func snapshotCount() throws -> Int {
        try cycleCount()
    }

    public func pruneOldSnapshots(olderThan date: Date) throws {
        let cutoff = ISO8601Helper.formatFractional(date)
        let cutoffHourTs = Int64(floor(date.timeIntervalSince1970 / 3600.0) * 3600.0)
        try lock.withLock {
            let cycleStmt = try prepare("DELETE FROM quota_cycles WHERE fetched_at < ? AND reset_at < ?;")
            defer { sqlite3_finalize(cycleStmt) }
            bindText(cycleStmt, index: 1, value: cutoff)
            bindText(cycleStmt, index: 2, value: cutoff)
            try stepDone(cycleStmt)

            let sliceStmt = try prepare("DELETE FROM quota_cycle_slices WHERE last_fetched_at < ?;")
            defer { sqlite3_finalize(sliceStmt) }
            bindText(sliceStmt, index: 1, value: cutoff)
            try stepDone(sliceStmt)

            let spendStmt = try prepare("DELETE FROM spend_hourly WHERE hour_ts < ?;")
            defer { sqlite3_finalize(spendStmt) }
            bindInt64(spendStmt, index: 1, value: cutoffHourTs)
            try stepDone(spendStmt)
        }
    }

    /// Removes previously seeded or reported `"source":"mock"` rows so switching
    /// to live adapters does not leave stale mock cards behind.
    public func purgeMockData() throws {
        try lock.withLock {
            try executeRaw("BEGIN IMMEDIATE;")
            do {
                try executeRaw("DELETE FROM account_latest WHERE payload_json LIKE '%\"source\":\"mock\"%';")
                try executeRaw("DELETE FROM quota_cycles WHERE source = 'mock';")
                try executeRaw("DELETE FROM quota_cycle_slices WHERE source = 'mock';")
                try executeRaw("DELETE FROM spend_hourly WHERE source = 'mock';")
                try executeRaw("COMMIT;")
            } catch {
                try? executeRaw("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - SQLite C Helpers

    private func queryCountUnlocked(table: String) throws -> Int {
        let sql = "SELECT COUNT(*) FROM \(table);"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        throw SQLiteStoreError.executeFailed(lastErrorMessage())
    }

    private func executeRaw(_ sql: String) throws {
        guard let db else { throw SQLiteStoreError.executeFailed("Database closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteStoreError.executeFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        guard let db else { throw SQLiteStoreError.prepareFailed("Database closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErrorMessage())
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindInt64(_ stmt: OpaquePointer?, index: Int32, value: Int64) {
        sqlite3_bind_int64(stmt, index, value)
    }

    private func bindDouble(_ stmt: OpaquePointer?, index: Int32, value: Double) {
        sqlite3_bind_double(stmt, index, value)
    }

    private func stepDone(_ stmt: OpaquePointer?) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            throw SQLiteStoreError.executeFailed(lastErrorMessage())
        }
    }

    private func columnText(_ stmt: OpaquePointer?, index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
