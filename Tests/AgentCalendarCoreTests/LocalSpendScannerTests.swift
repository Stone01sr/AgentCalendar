import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("LocalSpendScanner Tests")
struct LocalSpendScannerTests {
    @Test("Scans Claude JSONL logs, deduplicates streaming requestIds, and estimates USD")
    func claudeDeduplicationAndPricing() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-spend-\(UUID().uuidString)", isDirectory: true)
        let projectDir = tmpDir.appendingPathComponent("proj-a", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = projectDir.appendingPathComponent("session.jsonl")
        let content = """
        {"timestamp":"2026-12-18T08:10:00Z","requestId":"req_1","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":50,"cache_read_input_tokens":10000,"cache_creation_input_tokens":2000}}}
        {"timestamp":"2026-12-18T08:10:05Z","requestId":"req_1","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":500,"cache_read_input_tokens":10000,"cache_creation_input_tokens":2000}}}
        {"timestamp":"2026-12-18T09:15:00Z","requestId":"req_2","costUSD":0.42,"message":{"model":"claude-sonnet-4-5","usage":{"input_tokens":500,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        """
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let scanner = LocalSpendScanner()
        let since = ISO8601Helper.parse("2026-12-18T00:00:00Z")!
        let now = ISO8601Helper.parse("2026-12-18T12:00:00Z")!

        let buckets = scanner.scanClaudeHourlySpend(projectsDir: tmpDir, since: since, now: now)
        #expect(buckets.count == 2)

        // Hour 08:00: req_1 counted once using final output_tokens=500 (not 50+500)
        // Opus 5.5 rates: in=5/1M, out=25/1M, cacheRead=0.5/1M, cacheWrite=6.25/1M
        // 1000*5/1M + 500*25/1M + 10000*0.5/1M + 2000*6.25/1M = 0.005 + 0.0125 + 0.005 + 0.0125 = 0.035
        #expect(buckets[0].inputTokens == 1000)
        #expect(buckets[0].outputTokens == 500)
        #expect(buckets[0].cacheReadTokens == 10000)
        #expect(buckets[0].cacheWriteTokens == 2000)
        #expect(abs(buckets[0].costUsd - 0.035) < 0.0001)

        // Hour 09:00: explicit costUSD 0.42
        #expect(abs(buckets[1].costUsd - 0.42) < 0.0001)

        // Second scan hits cache and returns identical buckets
        let cachedBuckets = scanner.scanClaudeHourlySpend(projectsDir: tmpDir, since: since, now: now)
        #expect(cachedBuckets == buckets)
    }

    @Test("Scans Codex JSONL logs tracking turn_context model, cached subset subtraction, and duplicate total_tokens")
    func codexSpendParsing() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-spend-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("rollout.jsonl")
        let content = """
        {"timestamp":"2026-12-18T10:00:00Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-18T10:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":11000},"last_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":1000,"reasoning_output_tokens":200,"total_tokens":11000},"last_usage_includes_reasoning":true}}}
        {"timestamp":"2026-12-18T10:05:01Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":11000},"last_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":1000,"reasoning_output_tokens":200,"total_tokens":11000},"last_usage_includes_reasoning":true}}}
        """
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let scanner = LocalSpendScanner()
        let since = ISO8601Helper.parse("2026-12-18T00:00:00Z")!
        let now = ISO8601Helper.parse("2026-12-18T12:00:00Z")!
        let buckets = scanner.scanCodexHourlySpend(sessionsDir: tmpDir, since: since, now: now)

        #expect(buckets.count == 1)
        // uncachedInput = 10000 - 8000 = 2000; cacheRead = 8000; output = 1000; total = 11000
        #expect(buckets[0].inputTokens == 2000)
        #expect(buckets[0].cacheReadTokens == 8000)
        #expect(buckets[0].outputTokens == 1000)
        #expect(buckets[0].totalTokens == 11000)
        // 2000*2.5/1M + 1000*10/1M + 8000*0.25/1M = 0.005 + 0.010 + 0.002 = 0.017
        #expect(abs(buckets[0].costUsd - 0.017) < 0.0001)
    }

    @Test("Scans Antigravity transcript.jsonl splitting Gemini vs 3P groups")
    func agyTranscriptSpendSplitting() throws {
        let brainDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-spend-\(UUID().uuidString)", isDirectory: true)
        let convLogs = brainDir
            .appendingPathComponent("conv-1", isDirectory: true)
            .appendingPathComponent(".system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: convLogs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: brainDir) }

        let fileURL = convLogs.appendingPathComponent("transcript.jsonl")
        let content = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-18T11:10:00Z","model":"gemini-4-neon-high","input_tokens":10000,"cache_read_tokens":20000,"output_tokens":1000}
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-12-18T11:20:00Z","model":"claude-sonnet-5-5","input_tokens":5000,"cache_read_tokens":10000,"output_tokens":1000}
        """
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let scanner = LocalSpendScanner()
        let since = ISO8601Helper.parse("2026-12-18T00:00:00Z")!
        let now = ISO8601Helper.parse("2026-12-18T12:00:00Z")!
        let grouped = scanner.scanAgyHourlySpendByGroup(brainDir: brainDir, since: since, now: now)

        let gemini = try #require(grouped["agy-gemini"])
        #expect(gemini.count == 1)
        #expect(gemini[0].totalTokens == 31000)
        // Neon: in=2/1M, out=12/1M, cacheRead=0.2/1M -> 0.02 + 0.012 + 0.004 = 0.036
        #expect(abs(gemini[0].costUsd - 0.036) < 0.0001)

        let thirdParty = try #require(grouped["agy-3p"])
        #expect(thirdParty.count == 1)
        #expect(thirdParty[0].totalTokens == 16000)
    }

    @Test("Incremental byte-offset append updates Claude streaming requestId, Codex, and Agy without double-counting, and persists checkpoint")
    func incrementalByteOffsetAndCheckpointPersistence() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("inc-spend-\(UUID().uuidString)", isDirectory: true)
        let claudeProj = tmpRoot.appendingPathComponent("claude/proj", isDirectory: true)
        let codexDir = tmpRoot.appendingPathComponent("codex", isDirectory: true)
        let agyBrainLogs = tmpRoot.appendingPathComponent("agy/conv/.system_generated/logs", isDirectory: true)
        let checkpointFile = tmpRoot.appendingPathComponent("spend_scan_cache.json")

        try FileManager.default.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agyBrainLogs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let claudeFile = claudeProj.appendingPathComponent("s.jsonl")
        let codexFile = codexDir.appendingPathComponent("r.jsonl")
        let agyFile = agyBrainLogs.appendingPathComponent("transcript.jsonl")

        let since = ISO8601Helper.parse("2026-12-18T00:00:00Z")!
        let now = ISO8601Helper.parse("2026-12-18T23:00:00Z")!

        // Initial write (with newline at end)
        let c1 = """
        {"timestamp":"2026-12-18T08:10:00Z","requestId":"req_stream","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        """ + "\n"
        try c1.write(to: claudeFile, atomically: true, encoding: .utf8)

        let x1 = """
        {"timestamp":"2026-12-18T08:00:00Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-18T08:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":500},"last_token_usage":{"input_tokens":400,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":100,"total_tokens":500},"last_usage_includes_reasoning":true}}}
        """ + "\n"
        try x1.write(to: codexFile, atomically: true, encoding: .utf8)

        let a1 = """
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-18T08:10:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":0,"output_tokens":100}
        """ + "\n"
        try a1.write(to: agyFile, atomically: true, encoding: .utf8)

        let scannerA = LocalSpendScanner(checkpointPath: checkpointFile.path)
        let claudeFirst = scannerA.scanClaudeHourlySpend(projectsDir: claudeProj, since: since, now: now)
        let codexFirst = scannerA.scanCodexHourlySpend(sessionsDir: codexDir, since: since, now: now)
        let agyFirst = scannerA.scanAgyHourlySpendByGroup(brainDir: tmpRoot.appendingPathComponent("agy"), since: since, now: now)

        #expect(claudeFirst.first?.outputTokens == 100)
        #expect(codexFirst.first?.totalTokens == 500)
        #expect(agyFirst["agy-gemini"]?.first?.totalTokens == 1100)

        // Append updated streaming chunk for same Claude requestId, a second Codex turn, and updated Agy step_index=1
        func appendText(_ text: String, to url: URL) throws {
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data(text.utf8))
        }

        let c2 = "{\"timestamp\":\"2026-12-18T08:10:05Z\",\"requestId\":\"req_stream\",\"message\":{\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":600,\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}\n"
        let x2 = "{\"timestamp\":\"2026-12-18T08:15:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":900},\"last_token_usage\":{\"input_tokens\":300,\"cached_input_tokens\":0,\"cache_write_input_tokens\":0,\"output_tokens\":100,\"total_tokens\":400},\"last_usage_includes_reasoning\":true}}}\n"
        let a2 = "{\"step_index\":1,\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-12-18T08:10:02Z\",\"model\":\"gemini-4-neon-high\",\"input_tokens\":1000,\"cache_read_tokens\":0,\"output_tokens\":400}\n"

        try appendText(c2, to: claudeFile)
        try appendText(x2, to: codexFile)
        try appendText(a2, to: agyFile)

        let claudeSecond = scannerA.scanClaudeHourlySpend(projectsDir: claudeProj, since: since, now: now)
        let codexSecond = scannerA.scanCodexHourlySpend(sessionsDir: codexDir, since: since, now: now)
        let agySecond = scannerA.scanAgyHourlySpendByGroup(brainDir: tmpRoot.appendingPathComponent("agy"), since: since, now: now)

        // Streaming dedup replaced 100 -> 600 (NOT 100 + 600 = 700)
        #expect(claudeSecond.first?.outputTokens == 600)
        // Codex incremented 500 + 400 = 900 using preserved turn_context model
        #expect(codexSecond.first?.totalTokens == 900)
        // Agy step_index=1 updated 100 -> 400 output (total 1400)
        #expect(agySecond["agy-gemini"]?.first?.totalTokens == 1400)

        // Fresh scannerB loads checkpoint from disk and produces exact same buckets
        #expect(FileManager.default.fileExists(atPath: checkpointFile.path))
        let scannerB = LocalSpendScanner(checkpointPath: checkpointFile.path)
        #expect(scannerB.scanClaudeHourlySpend(projectsDir: claudeProj, since: since, now: now) == claudeSecond)
        #expect(scannerB.scanCodexHourlySpend(sessionsDir: codexDir, since: since, now: now) == codexSecond)
        #expect(scannerB.scanAgyHourlySpendByGroup(brainDir: tmpRoot.appendingPathComponent("agy"), since: since, now: now) == agySecond)
    }
}
