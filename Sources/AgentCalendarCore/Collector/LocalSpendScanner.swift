import Foundation

public enum ModelPricing {
    /// Estimates equivalent API USD cost for a single turn/request.
    public static func estimateCostUsd(
        model: String?,
        provider: Provider,
        inputTokens: Int64,
        outputTokens: Int64,
        cacheReadTokens: Int64,
        cacheWriteTokens: Int64
    ) -> Double {
        let m = (model ?? "").lowercased()
        let rates: (input: Double, output: Double, cacheRead: Double, cacheWrite: Double)

        if provider == .claude || m.contains("claude") {
            let isLegacyOpus4 = m.contains("opus-4-1") || m.contains("opus-4.1")
                || m.contains("opus-4-0") || m.contains("opus-4.0")
                || (m.contains("opus-4") && !m.contains("opus-4-5") && !m.contains("opus-4.5") && !m.contains("opus-4-6") && !m.contains("opus-4.6"))
            if isLegacyOpus4 {
                rates = (15.0, 75.0, 1.50, 18.75)
            } else if m.contains("opus") {
                rates = (5.0, 25.0, 0.50, 6.25)
            } else if m.contains("haiku") {
                rates = (1.0, 5.0, 0.10, 1.25)
            } else {
                rates = (3.0, 15.0, 0.30, 3.75)
            }
        } else if provider == .codex || m.contains("gpt") || m.contains("codex") || m.contains("o3") || m.contains("o4") {
            if m.contains("pro") {
                rates = (15.0, 60.0, 1.50, 0)
            } else if m.contains("mini") || m.contains("nano") || m.contains("spark") {
                rates = (0.25, 2.0, 0.025, 0)
            } else {
                rates = (2.50, 10.0, 0.25, 0)
            }
        } else {
            if m.contains("hydrogen") || m.contains("flash") || m.contains("lite") {
                rates = (0.30, 2.50, 0.03, 0)
            } else {
                rates = (2.00, 12.0, 0.20, 0)
            }
        }

        let perMillion = 1_000_000.0
        let cost = (Double(max(0, inputTokens)) * rates.input
            + Double(max(0, outputTokens)) * rates.output
            + Double(max(0, cacheReadTokens)) * rates.cacheRead
            + Double(max(0, cacheWriteTokens)) * rates.cacheWrite) / perMillion
        return max(0, cost)
    }
}

/// Incrementally scans local Claude Code, Codex, and Antigravity (`agy`) JSONL logs
/// using 64 KB streaming `FileHandle` reads, per-file byte offsets, and optional
/// disk-backed checkpoint persistence.
public final class LocalSpendScanner: @unchecked Sendable {
    public static var defaultCheckpointPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("AgentCalendar", isDirectory: true)
            .appendingPathComponent("spend_scan_cache.json")
            .path
    }

    public static let shared = LocalSpendScanner(checkpointPath: defaultCheckpointPath)

    private struct SpendAccum: Codable, Sendable {
        var costUsd: Double = 0
        var inputTokens: Int64 = 0
        var outputTokens: Int64 = 0
        var cacheReadTokens: Int64 = 0
        var cacheWriteTokens: Int64 = 0

        mutating func add(cost: Double, input: Int64, output: Int64, cacheRead: Int64, cacheWrite: Int64) {
            costUsd += max(0, cost)
            inputTokens += max(0, input)
            outputTokens += max(0, output)
            cacheReadTokens += max(0, cacheRead)
            cacheWriteTokens += max(0, cacheWrite)
        }

        mutating func subtract(cost: Double, input: Int64, output: Int64, cacheRead: Int64, cacheWrite: Int64) {
            costUsd = max(0, costUsd - cost)
            inputTokens = max(0, inputTokens - input)
            outputTokens = max(0, outputTokens - output)
            cacheReadTokens = max(0, cacheReadTokens - cacheRead)
            cacheWriteTokens = max(0, cacheWriteTokens - cacheWrite)
        }
    }

    private struct ClaudeDedupRecord: Codable, Sendable {
        let hourTs: Int64
        let costUsd: Double
        let input: Int64
        let output: Int64
        let cacheRead: Int64
        let cacheWrite: Int64
    }

    private struct AgyDedupRecord: Codable, Sendable {
        let groupKey: String
        let hourTs: Int64
        let costUsd: Double
        let input: Int64
        let output: Int64
        let cacheRead: Int64
    }

    private struct CachedFileSpend: Codable, Sendable {
        var mtimeTs: Double
        var fileSize: Int64
        var byteOffset: UInt64
        var byKey: [String: [Int64: SpendAccum]]
        var claudeDedup: [String: ClaudeDedupRecord]
        var codexCurrentModel: String?
        var codexLastTotalTokens: Int64?
        var agyDedup: [Int: AgyDedupRecord]
        var lineCounter: Int

        init(
            mtimeTs: Double = 0,
            fileSize: Int64 = 0,
            byteOffset: UInt64 = 0,
            byKey: [String: [Int64: SpendAccum]] = [:],
            claudeDedup: [String: ClaudeDedupRecord] = [:],
            codexCurrentModel: String? = nil,
            codexLastTotalTokens: Int64? = nil,
            agyDedup: [Int: AgyDedupRecord] = [:],
            lineCounter: Int = 0
        ) {
            self.mtimeTs = mtimeTs
            self.fileSize = fileSize
            self.byteOffset = byteOffset
            self.byKey = byKey
            self.claudeDedup = claudeDedup
            self.codexCurrentModel = codexCurrentModel
            self.codexLastTotalTokens = codexLastTotalTokens
            self.agyDedup = agyDedup
            self.lineCounter = lineCounter
        }
    }

    private struct CheckpointPayload: Codable {
        let version: Int
        let files: [String: CachedFileSpend]
    }

    private enum LogKind {
        case claude
        case codex
        case agy
    }

    private let lock = NSLock()
    private let checkpointPath: String?
    private var fileCache: [String: CachedFileSpend] = [:]
    private var lastFullSyncByProvider: [String: Date] = [:]

    public init(checkpointPath: String? = nil) {
        self.checkpointPath = checkpointPath
        if let checkpointPath {
            self.fileCache = Self.loadCheckpoint(from: checkpointPath)
        }
    }

    // MARK: - Sync-Windowed Collection Helpers (for Adapters)

    public func collectClaudeSpend(now: Date = Date()) -> (buckets: [HourlySpendBucket], todayCostUsd: Double) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dir = URL(fileURLWithPath: "\(home)/.claude/projects")
        let syncSince = resolveSyncWindowStart(providerKey: "claude", now: now)
        let allBuckets = scanClaudeHourlySpend(projectsDir: dir, since: syncSince, now: now)
        let todayStartTs = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let todayUsd = allBuckets.filter { $0.hourTs >= todayStartTs }.reduce(0) { $0 + $1.costUsd }
        return (allBuckets, (todayUsd * 100).rounded() / 100)
    }

    public func collectCodexSpend(now: Date = Date()) -> (buckets: [HourlySpendBucket], todayCostUsd: Double) {
        let codexHome: String
        if let envHome = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envHome.isEmpty {
            codexHome = NSString(string: envHome).expandingTildeInPath
        } else {
            codexHome = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.codex"
        }
        let dir = URL(fileURLWithPath: "\(codexHome)/sessions")
        let syncSince = resolveSyncWindowStart(providerKey: "codex", now: now)
        let allBuckets = scanCodexHourlySpend(sessionsDir: dir, since: syncSince, now: now)
        let todayStartTs = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let todayUsd = allBuckets.filter { $0.hourTs >= todayStartTs }.reduce(0) { $0 + $1.costUsd }
        return (allBuckets, (todayUsd * 100).rounded() / 100)
    }

    public func collectAgySpendByGroup(now: Date = Date()) -> (bucketsByGroup: [String: [HourlySpendBucket]], todayCostByGroup: [String: Double]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dir = URL(fileURLWithPath: "\(home)/.gemini/antigravity-cli/brain")
        let syncSince = resolveSyncWindowStart(providerKey: "agy", now: now)
        let grouped = scanAgyHourlySpendByGroup(brainDir: dir, since: syncSince, now: now)
        let todayStartTs = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        var todayMap: [String: Double] = [:]
        for (group, list) in grouped {
            let sum = list.filter { $0.hourTs >= todayStartTs }.reduce(0) { $0 + $1.costUsd }
            todayMap[group] = (sum * 100).rounded() / 100
        }
        return (grouped, todayMap)
    }

    private func resolveSyncWindowStart(providerKey: String, now: Date) -> Date {
        lock.withLock {
            if let lastFull = lastFullSyncByProvider[providerKey],
               now.timeIntervalSince(lastFull) < 1800 {
                return now.addingTimeInterval(-48 * 3600)
            }
            lastFullSyncByProvider[providerKey] = now
            return now.addingTimeInterval(-35 * 86400)
        }
    }

    // MARK: - Direct Directory Scanners (also used by tests)

    public func scanClaudeHourlySpend(
        projectsDir: URL,
        since: Date,
        now: Date = Date()
    ) -> [HourlySpendBucket] {
        let urls = collectMatchingFiles(in: projectsDir, minMtime: since.addingTimeInterval(-3600)) { url in
            url.pathExtension == "jsonl"
        }
        let merged = scanAndMerge(
            urls: urls,
            kind: .claude,
            minHourTs: hourTimestamp(for: since),
            maxHourTs: hourTimestamp(for: now),
            now: now
        )
        return toSortedBuckets(merged["default"] ?? [:])
    }

    public func scanCodexHourlySpend(
        sessionsDir: URL,
        since: Date,
        now: Date = Date()
    ) -> [HourlySpendBucket] {
        let urls = collectMatchingFiles(in: sessionsDir, minMtime: since.addingTimeInterval(-3600)) { url in
            url.pathExtension == "jsonl"
        }
        let merged = scanAndMerge(
            urls: urls,
            kind: .codex,
            minHourTs: hourTimestamp(for: since),
            maxHourTs: hourTimestamp(for: now),
            now: now
        )
        return toSortedBuckets(merged["default"] ?? [:])
    }

    public func scanAgyHourlySpendByGroup(
        brainDir: URL,
        since: Date,
        now: Date = Date()
    ) -> [String: [HourlySpendBucket]] {
        let urls = collectMatchingFiles(in: brainDir, minMtime: since.addingTimeInterval(-3600)) { url in
            url.lastPathComponent == "transcript.jsonl"
        }
        let merged = scanAndMerge(
            urls: urls,
            kind: .agy,
            minHourTs: hourTimestamp(for: since),
            maxHourTs: hourTimestamp(for: now),
            now: now
        )
        var result: [String: [HourlySpendBucket]] = [:]
        for (groupKey, hourMap) in merged {
            result[groupKey] = toSortedBuckets(hourMap)
        }
        return result
    }

    // MARK: - Incremental Streaming & Cache Management

    private func collectMatchingFiles(
        in rootDir: URL,
        minMtime: Date,
        predicate: (URL) -> Bool
    ) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var result: [URL] = []
        for case let fileURL as URL in enumerator {
            guard predicate(fileURL) else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile != false else { continue }
            if let mtime = values?.contentModificationDate, mtime < minMtime {
                continue
            }
            result.append(fileURL)
        }
        return result
    }

    private func scanAndMerge(
        urls: [URL],
        kind: LogKind,
        minHourTs: Int64,
        maxHourTs: Int64,
        now: Date
    ) -> [String: [Int64: SpendAccum]] {
        var combined: [String: [Int64: SpendAccum]] = [:]
        var didMutateCache = false

        // Evict stale entries older than 40 days from cache
        let evictionCutoffTs = now.addingTimeInterval(-40 * 86400).timeIntervalSince1970
        lock.withLock {
            let staleKeys = fileCache.compactMap { (key, val) -> String? in
                val.mtimeTs < evictionCutoffTs ? key : nil
            }
            if !staleKeys.isEmpty {
                for key in staleKeys {
                    fileCache.removeValue(forKey: key)
                }
                didMutateCache = true
            }
        }

        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtimeTs = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let fileSize = Int64(values?.fileSize ?? -1)
            let cacheKey = url.path

            let existingCached = lock.withLock { fileCache[cacheKey] }
            let perFile: [String: [Int64: SpendAccum]]

            if let existing = existingCached,
               abs(existing.mtimeTs - mtimeTs) < 0.0001,
               existing.fileSize == fileSize,
               fileSize >= 0 {
                perFile = existing.byKey
            } else {
                var state: CachedFileSpend
                let startOffset: UInt64
                if let existing = existingCached,
                   fileSize >= 0,
                   fileSize > existing.fileSize,
                   existing.byteOffset <= UInt64(fileSize) {
                    state = existing
                    startOffset = existing.byteOffset
                } else {
                    state = CachedFileSpend()
                    startOffset = 0
                }

                Self.parseFileIncrementally(url: url, kind: kind, startingAt: startOffset, state: &state)
                state.mtimeTs = mtimeTs
                state.fileSize = fileSize
                perFile = state.byKey

                if fileSize >= 0 {
                    lock.withLock {
                        fileCache[cacheKey] = state
                    }
                    didMutateCache = true
                }
            }

            for (groupKey, hours) in perFile {
                for (hourTs, acc) in hours where hourTs >= minHourTs && hourTs <= maxHourTs {
                    var existing = combined[groupKey, default: [:]][hourTs] ?? SpendAccum()
                    existing.add(
                        cost: acc.costUsd,
                        input: acc.inputTokens,
                        output: acc.outputTokens,
                        cacheRead: acc.cacheReadTokens,
                        cacheWrite: acc.cacheWriteTokens
                    )
                    combined[groupKey, default: [:]][hourTs] = existing
                }
            }
        }

        if didMutateCache, let checkpointPath {
            let snapshot = lock.withLock { fileCache }
            Self.saveCheckpoint(snapshot, to: checkpointPath, now: now)
        }

        return combined
    }

    private func toSortedBuckets(_ map: [Int64: SpendAccum]) -> [HourlySpendBucket] {
        map.keys.sorted().compactMap { hourTs in
            guard let acc = map[hourTs] else { return nil }
            guard acc.costUsd > 0 || acc.inputTokens > 0 || acc.outputTokens > 0 || acc.cacheReadTokens > 0 || acc.cacheWriteTokens > 0 else {
                return nil
            }
            return HourlySpendBucket(
                hourTs: hourTs,
                costUsd: (acc.costUsd * 10000).rounded() / 10000,
                inputTokens: acc.inputTokens,
                outputTokens: acc.outputTokens,
                cacheReadTokens: acc.cacheReadTokens,
                cacheWriteTokens: acc.cacheWriteTokens
            )
        }
    }

    private func hourTimestamp(for date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / 3600.0) * 3600.0)
    }

    // MARK: - 64 KB Streaming Line Reader

    private static func streamLines(
        of url: URL,
        startingAt offset: UInt64,
        chunkSize: Int = 65_536,
        onLine: (Data) -> Void,
        onTrailingLine: (Data) -> Bool
    ) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return offset
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: offset)
        } catch {
            return offset
        }

        var consumedOffset = offset
        var remainder = Data()
        let newlineByte: UInt8 = 0x0A
        let crByte: UInt8 = 0x0D

        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            remainder.append(chunk)

            var searchStart = remainder.startIndex
            while let nlIndex = remainder[searchStart...].firstIndex(of: newlineByte) {
                var lineEnd = nlIndex
                if lineEnd > searchStart && remainder[remainder.index(before: lineEnd)] == crByte {
                    lineEnd = remainder.index(before: lineEnd)
                }
                if lineEnd > searchStart {
                    onLine(Data(remainder[searchStart..<lineEnd]))
                }
                consumedOffset += UInt64(remainder.distance(from: searchStart, to: nlIndex) + 1)
                searchStart = remainder.index(after: nlIndex)
            }

            if searchStart > remainder.startIndex {
                remainder = Data(remainder[searchStart...])
            }
        }

        if !remainder.isEmpty {
            let trimmed = trimWhitespaceBytes(remainder)
            if trimmed.isEmpty {
                consumedOffset += UInt64(remainder.count)
            } else if onTrailingLine(trimmed) {
                consumedOffset += UInt64(remainder.count)
            }
        }

        return consumedOffset
    }

    private static func trimWhitespaceBytes(_ data: Data) -> Data {
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0D, 0x0A]
        guard let first = data.firstIndex(where: { !whitespace.contains($0) }),
              let last = data.lastIndex(where: { !whitespace.contains($0) }),
              first <= last else {
            return Data()
        }
        return Data(data[first...last])
    }

    // MARK: - Checkpoint Persistence

    private static func loadCheckpoint(from path: String) -> [String: CachedFileSpend] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode(CheckpointPayload.self, from: data),
              decoded.version == 1 else {
            return [:]
        }
        return decoded.files
    }

    private static func saveCheckpoint(_ files: [String: CachedFileSpend], to path: String, now: Date) {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Strip dedup maps for immutable files older than 24h so checkpoint stays compact.
        let activeCutoffTs = now.addingTimeInterval(-86400).timeIntervalSince1970
        var compactFiles: [String: CachedFileSpend] = [:]
        compactFiles.reserveCapacity(files.count)
        for (key, var entry) in files {
            if entry.mtimeTs < activeCutoffTs {
                entry.claudeDedup.removeAll()
                entry.agyDedup.removeAll()
            }
            compactFiles[key] = entry
        }

        let payload = CheckpointPayload(version: 1, files: compactFiles)
        if let encoded = try? JSONEncoder().encode(payload) {
            try? encoded.write(to: url, options: .atomic)
        }
    }

    // MARK: - Incremental Per-Provider Line Parsers

    private static let usageNeedle = Data("\"usage\"".utf8)
    private static let turnContextNeedle = Data("turn_context".utf8)
    private static let tokenCountNeedle = Data("token_count".utf8)
    private static let plannerNeedle = Data("PLANNER_RESPONSE".utf8)

    private struct ClaudeLogLine: Decodable {
        struct Message: Decodable {
            struct Usage: Decodable {
                let inputTokens: Int64?
                let outputTokens: Int64?
                let cacheReadInputTokens: Int64?
                let cacheCreationInputTokens: Int64?

                enum CodingKeys: String, CodingKey {
                    case inputTokens = "input_tokens"
                    case outputTokens = "output_tokens"
                    case cacheReadInputTokens = "cache_read_input_tokens"
                    case cacheCreationInputTokens = "cache_creation_input_tokens"
                }
            }
            let id: String?
            let model: String?
            let usage: Usage?
        }

        let timestamp: String?
        let requestId: String?
        let costUSD: Double?
        let message: Message?
    }

    private struct CodexLogLine: Decodable {
        struct Payload: Decodable {
            struct Info: Decodable {
                struct UsageBlock: Decodable {
                    let inputTokens: Int64?
                    let cachedInputTokens: Int64?
                    let cacheWriteInputTokens: Int64?
                    let outputTokens: Int64?
                    let reasoningOutputTokens: Int64?
                    let totalTokens: Int64?

                    enum CodingKeys: String, CodingKey {
                        case inputTokens = "input_tokens"
                        case cachedInputTokens = "cached_input_tokens"
                        case cacheWriteInputTokens = "cache_write_input_tokens"
                        case outputTokens = "output_tokens"
                        case reasoningOutputTokens = "reasoning_output_tokens"
                        case totalTokens = "total_tokens"
                    }
                }

                let totalTokenUsage: UsageBlock?
                let lastTokenUsage: UsageBlock?
                let lastUsageIncludesReasoning: Bool?

                enum CodingKeys: String, CodingKey {
                    case totalTokenUsage = "total_token_usage"
                    case lastTokenUsage = "last_token_usage"
                    case lastUsageIncludesReasoning = "last_usage_includes_reasoning"
                }
            }

            let type: String?
            let model: String?
            let info: Info?
        }

        let timestamp: String?
        let type: String?
        let model: String?
        let payload: Payload?
    }

    private struct AgyTranscriptLine: Decodable {
        let stepIndex: Int?
        let type: String?
        let createdAt: String?
        let model: String?
        let inputTokens: Int64?
        let cacheReadTokens: Int64?
        let outputTokens: Int64?

        enum CodingKeys: String, CodingKey {
            case stepIndex = "step_index"
            case type
            case createdAt = "created_at"
            case model
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
        }
    }

    private static func parseFileIncrementally(
        url: URL,
        kind: LogKind,
        startingAt offset: UInt64,
        state: inout CachedFileSpend
    ) {
        let decoder = JSONDecoder()
        var localState = state

        let newOffset = streamLines(
            of: url,
            startingAt: offset,
            onLine: { lineData in
                _ = processLine(lineData, kind: kind, decoder: decoder, state: &localState)
            },
            onTrailingLine: { trailingData in
                // Only advance past a trailing line without '\n' if it is complete JSON.
                guard (try? JSONSerialization.jsonObject(with: trailingData)) != nil else {
                    return false
                }
                _ = processLine(trailingData, kind: kind, decoder: decoder, state: &localState)
                return true
            }
        )

        localState.byteOffset = newOffset
        state = localState
    }

    private static func processLine(
        _ lineData: Data,
        kind: LogKind,
        decoder: JSONDecoder,
        state: inout CachedFileSpend
    ) -> Bool {
        state.lineCounter += 1

        switch kind {
        case .claude:
            guard lineData.range(of: usageNeedle) != nil,
                  let entry = try? decoder.decode(ClaudeLogLine.self, from: lineData),
                  let usage = entry.message?.usage,
                  let tsStr = entry.timestamp,
                  let date = ISO8601Helper.parse(tsStr) else {
                return false
            }

            let input = max(0, usage.inputTokens ?? 0)
            let output = max(0, usage.outputTokens ?? 0)
            let cacheRead = max(0, usage.cacheReadInputTokens ?? 0)
            let cacheWrite = max(0, usage.cacheCreationInputTokens ?? 0)
            guard input + output + cacheRead + cacheWrite > 0 else { return true }

            let cost: Double
            if let explicitCost = entry.costUSD, explicitCost > 0 {
                cost = explicitCost
            } else {
                cost = ModelPricing.estimateCostUsd(
                    model: entry.message?.model,
                    provider: .claude,
                    inputTokens: input,
                    outputTokens: output,
                    cacheReadTokens: cacheRead,
                    cacheWriteTokens: cacheWrite
                )
            }

            let hourTs = Int64(floor(date.timeIntervalSince1970 / 3600.0) * 3600.0)
            let dedupKey = entry.requestId ?? entry.message?.id ?? "line-\(state.lineCounter)"

            var defaultMap = state.byKey["default"] ?? [:]
            if let prev = state.claudeDedup[dedupKey] {
                var prevAcc = defaultMap[prev.hourTs] ?? SpendAccum()
                prevAcc.subtract(
                    cost: prev.costUsd,
                    input: prev.input,
                    output: prev.output,
                    cacheRead: prev.cacheRead,
                    cacheWrite: prev.cacheWrite
                )
                defaultMap[prev.hourTs] = prevAcc
            }

            var acc = defaultMap[hourTs] ?? SpendAccum()
            acc.add(cost: cost, input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            defaultMap[hourTs] = acc
            state.byKey["default"] = defaultMap
            state.claudeDedup[dedupKey] = ClaudeDedupRecord(
                hourTs: hourTs,
                costUsd: cost,
                input: input,
                output: output,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite
            )
            return true

        case .codex:
            let hasTurn = lineData.range(of: turnContextNeedle) != nil
            let hasToken = lineData.range(of: tokenCountNeedle) != nil
            guard hasTurn || hasToken,
                  let entry = try? decoder.decode(CodexLogLine.self, from: lineData) else {
                return false
            }

            if entry.type == "turn_context" || entry.payload?.type == "turn_context" {
                if let m = entry.payload?.model ?? entry.model, !m.isEmpty {
                    state.codexCurrentModel = m
                }
                return true
            }

            guard entry.payload?.type == "token_count",
                  let info = entry.payload?.info,
                  let last = info.lastTokenUsage,
                  let tsStr = entry.timestamp,
                  let date = ISO8601Helper.parse(tsStr) else {
                return false
            }

            if let cumulativeTotal = info.totalTokenUsage?.totalTokens {
                if cumulativeTotal == state.codexLastTotalTokens {
                    return true
                }
                state.codexLastTotalTokens = cumulativeTotal
            }

            let rawInput = max(0, last.inputTokens ?? 0)
            let cacheRead = min(rawInput, max(0, last.cachedInputTokens ?? 0))
            let uncachedInput = max(0, rawInput - cacheRead)
            let cacheWrite = max(0, last.cacheWriteInputTokens ?? 0)
            var output = max(0, last.outputTokens ?? 0)
            if info.lastUsageIncludesReasoning == false {
                output += max(0, last.reasoningOutputTokens ?? 0)
            }
            guard uncachedInput + cacheRead + cacheWrite + output > 0 else { return true }

            let cost = ModelPricing.estimateCostUsd(
                model: state.codexCurrentModel,
                provider: .codex,
                inputTokens: uncachedInput,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            )

            let hourTs = Int64(floor(date.timeIntervalSince1970 / 3600.0) * 3600.0)
            var defaultMap = state.byKey["default"] ?? [:]
            var acc = defaultMap[hourTs] ?? SpendAccum()
            acc.add(cost: cost, input: uncachedInput, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            defaultMap[hourTs] = acc
            state.byKey["default"] = defaultMap
            return true

        case .agy:
            guard lineData.range(of: plannerNeedle) != nil,
                  let entry = try? decoder.decode(AgyTranscriptLine.self, from: lineData),
                  entry.type == "PLANNER_RESPONSE",
                  let createdAt = entry.createdAt,
                  let date = ISO8601Helper.parse(createdAt) else {
                return false
            }

            let input = max(0, entry.inputTokens ?? 0)
            let cacheRead = max(0, entry.cacheReadTokens ?? 0)
            let output = max(0, entry.outputTokens ?? 0)
            guard input + cacheRead + output > 0 else { return true }

            let modelLower = (entry.model ?? "").lowercased()
            let groupKey = (modelLower.contains("claude") || modelLower.contains("gpt") || modelLower.contains("3p"))
                ? "agy-3p"
                : "agy-gemini"

            let cost = ModelPricing.estimateCostUsd(
                model: entry.model,
                provider: .agy,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: 0
            )
            let hourTs = Int64(floor(date.timeIntervalSince1970 / 3600.0) * 3600.0)

            if let stepIdx = entry.stepIndex, let prev = state.agyDedup[stepIdx] {
                var prevMap = state.byKey[prev.groupKey] ?? [:]
                var prevAcc = prevMap[prev.hourTs] ?? SpendAccum()
                prevAcc.subtract(
                    cost: prev.costUsd,
                    input: prev.input,
                    output: prev.output,
                    cacheRead: prev.cacheRead,
                    cacheWrite: 0
                )
                prevMap[prev.hourTs] = prevAcc
                state.byKey[prev.groupKey] = prevMap
            }

            var groupMap = state.byKey[groupKey] ?? [:]
            var acc = groupMap[hourTs] ?? SpendAccum()
            acc.add(cost: cost, input: input, output: output, cacheRead: cacheRead, cacheWrite: 0)
            groupMap[hourTs] = acc
            state.byKey[groupKey] = groupMap

            if let stepIdx = entry.stepIndex {
                state.agyDedup[stepIdx] = AgyDedupRecord(
                    groupKey: groupKey,
                    hourTs: hourTs,
                    costUsd: cost,
                    input: input,
                    output: output,
                    cacheRead: cacheRead
                )
            }
            return true
        }
    }
}
