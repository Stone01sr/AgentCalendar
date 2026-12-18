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

public struct StoredSnapshotRow: Sendable, Equatable {
    public let id: Int64
    public let machineId: String
    public let accountId: String
    public let provider: String
    public let fetchedAt: String
    public let receivedAt: String
    public let report: QuotaReport
}

/// Thread-safe SQLite WAL storage for `machines`, `account_latest`, and `quota_snapshots`.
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

        CREATE TABLE IF NOT EXISTS quota_snapshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            machine_id TEXT NOT NULL,
            account_id TEXT NOT NULL,
            provider TEXT NOT NULL,
            fetched_at TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            received_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_snapshots_account_provider_fetched
            ON quota_snapshots (account_id, provider, fetched_at);
        """
        try executeRaw(schemaSQL)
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

                let insertSnapshotSQL = """
                INSERT INTO quota_snapshots (machine_id, account_id, provider, fetched_at, payload_json, received_at)
                VALUES (?, ?, ?, ?, ?, ?);
                """

                let machineStmt = try prepare(upsertMachineSQL)
                defer { sqlite3_finalize(machineStmt) }

                let latestStmt = try prepare(upsertLatestSQL)
                defer { sqlite3_finalize(latestStmt) }

                let snapshotStmt = try prepare(insertSnapshotSQL)
                defer { sqlite3_finalize(snapshotStmt) }

                for report in reports {
                    let payloadData = try encoder.encode(report)
                    let payloadJSON = String(decoding: payloadData, as: UTF8.self)
                    let normalizedFetchedAt = ISO8601Helper.parse(report.fetchedAt).map { ISO8601Helper.formatFractional($0) } ?? report.fetchedAt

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

                    sqlite3_reset(snapshotStmt)
                    sqlite3_clear_bindings(snapshotStmt)
                    bindText(snapshotStmt, index: 1, value: report.machineId)
                    bindText(snapshotStmt, index: 2, value: report.accountId)
                    bindText(snapshotStmt, index: 3, value: report.provider.rawValue)
                    bindText(snapshotStmt, index: 4, value: normalizedFetchedAt)
                    bindText(snapshotStmt, index: 5, value: payloadJSON)
                    bindText(snapshotStmt, index: 6, value: receivedISO)
                    try stepDone(snapshotStmt)
                }

                try executeRaw("COMMIT;")
            } catch {
                try? executeRaw("ROLLBACK;")
                throw error
            }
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

    public func fetchSnapshots(since: Date) throws -> [StoredSnapshotRow] {
        let sinceISO = ISO8601Helper.formatFractional(since)
        return try lock.withLock {
            let sql = """
            SELECT id, machine_id, account_id, provider, fetched_at, payload_json, received_at
            FROM quota_snapshots
            WHERE fetched_at >= ?
            ORDER BY fetched_at ASC, id ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sinceISO)

            var rows: [StoredSnapshotRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let machineId = columnText(stmt, index: 1)
                    let accountId = columnText(stmt, index: 2)
                    let provider = columnText(stmt, index: 3)
                    let fetchedAt = columnText(stmt, index: 4)
                    let json = columnText(stmt, index: 5)
                    let receivedAt = columnText(stmt, index: 6)
                    if let data = json.data(using: .utf8),
                       let report = try? decoder.decode(QuotaReport.self, from: data) {
                        rows.append(StoredSnapshotRow(
                            id: id,
                            machineId: machineId,
                            accountId: accountId,
                            provider: provider,
                            fetchedAt: fetchedAt,
                            receivedAt: receivedAt,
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

    public func snapshotCount() throws -> Int {
        try lock.withLock {
            let sql = "SELECT COUNT(*) FROM quota_snapshots;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            throw SQLiteStoreError.executeFailed(lastErrorMessage())
        }
    }

    public func pruneOldSnapshots(olderThan date: Date) throws {
        let cutoff = ISO8601Helper.formatFractional(date)
        try lock.withLock {
            let stmt = try prepare("DELETE FROM quota_snapshots WHERE fetched_at < ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: cutoff)
            try stepDone(stmt)
        }
    }

    /// Removes previously seeded or reported `"source":"mock"` rows so switching
    /// to live adapters does not leave stale mock cards behind.
    public func purgeMockData() throws {
        try lock.withLock {
            try executeRaw("BEGIN IMMEDIATE;")
            do {
                try executeRaw("DELETE FROM account_latest WHERE payload_json LIKE '%\"source\":\"mock\"%';")
                try executeRaw("DELETE FROM quota_snapshots WHERE payload_json LIKE '%\"source\":\"mock\"%';")
                try executeRaw("COMMIT;")
            } catch {
                try? executeRaw("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - SQLite C Helpers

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
