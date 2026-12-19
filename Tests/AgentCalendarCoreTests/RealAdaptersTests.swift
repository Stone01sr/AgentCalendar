import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("Real Adapters, Mock Purge & Defaults Tests")
struct RealAdaptersTests {
    @Test("ClaudeAdapter parses live Anthropic usage JSON with +00:00 resets_at and utilization_precise")
    func claudeLiveResponseParsing() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 12.0,
            "utilization_precise": 12.4,
            "resets_at": "2026-12-18T09:20:00+00:00"
          },
          "seven_day": {
            "utilization": 92.0,
            "utilization_precise": 91.4,
            "resets_at": "2026-12-18T17:00:00+00:00"
          }
        }
        """
        let now = Date(timeIntervalSince1970: 1_766_046_000)
        let report = try ClaudeAdapter.parseUsageResponse(
            Data(json.utf8),
            machineId: "mac-main",
            accountId: "claude-12345678",
            plan: "Pro",
            now: now
        )

        #expect(report.provider == .claude)
        #expect(report.status == .ok)
        #expect(report.source == .localTokenApi)
        #expect(report.windows.count == 2)
        #expect(report.windows[0].windowType == .h5)
        #expect(report.windows[0].used == 12.4)
        #expect(report.windows[0].resetAt == "2026-12-18T09:20:00Z")
        #expect(report.windows[1].windowType == .d7)
        #expect(report.windows[1].used == 91.4)
    }

    @Test("CodexAdapter parses live ChatGPT wham/usage JSON and session JSONL fallback")
    func codexLiveAndFallbackParsing() throws {
        let liveJSON = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 42,
              "limit_window_seconds": 18000,
              "reset_at": 1797584362
            },
            "secondary_window": {
              "used_percent": 37,
              "limit_window_seconds": 604800,
              "reset_at": 1797993177
            }
          }
        }
        """
        let now = Date()
        let report = try CodexAdapter.parseUsageResponse(
            Data(liveJSON.utf8),
            machineId: "mac-main",
            accountId: "codex-abcdef12",
            now: now
        )

        #expect(report.provider == .codex)
        #expect(report.plan == "Plus")
        #expect(report.status == .ok)
        #expect(report.source == .localTokenApi)
        #expect(report.windows.count == 2)
        #expect(report.windows[0].windowType == .h5)
        #expect(report.windows[0].used == 42)
        #expect(report.windows[1].windowType == .d7)
        #expect(report.windows[1].used == 37)

        let sessionLine = """
        {"timestamp":"2026-12-17T03:15:48.142Z","payload":{"rate_limits":{"primary":{"used_percent":4.0,"window_minutes":300,"resets_at":1797495106},"secondary":{"used_percent":30.0,"window_minutes":10080,"resets_at":1797993178},"plan_type":"plus"}}}
        """
        let fallback = CodexAdapter.parseSessionRateLimitsLine(
            Data(sessionLine.utf8),
            machineId: "mac-main",
            accountId: "codex-abcdef12",
            now: now
        )
        #expect(fallback != nil)
        #expect(fallback?.status == .stale)
        #expect(fallback?.source == .logEstimate)
        #expect(fallback?.windows.count == 2)
        #expect(fallback?.windows[0].used == 4.0)
        #expect(fallback?.windows[1].used == 30.0)
    }

    @Test("AgyAdapter parses agy usage --json into independent Gemini and 3P cards")
    func agyLiveJSONParsing() throws {
        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "window": "weekly",
                      "remaining_fraction": 0.67,
                      "reset_time": "2026-12-22T05:24:32Z"
                    },
                    {
                      "id": "gemini-5h",
                      "window": "5h",
                      "remaining_fraction": 0.99,
                      "reset_time": "2026-12-18T13:22:23Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "window": "weekly",
                      "remaining_fraction": 1
                    },
                    {
                      "id": "3p-5h",
                      "window": "5h",
                      "remaining_fraction": 1
                    }
                  ]
                }
              ]
            }
          }
        }
        """
        let now = Date()
        let reports = try AgyAdapter.parseUsageJSON(Data(agyJSON.utf8), machineId: "mac-main", now: now)
        #expect(reports.count == 2)

        let gem = try #require(reports.first(where: { $0.accountId == "agy-gemini" }))
        #expect(gem.provider == .agy)
        #expect(gem.source == .cliStatus)
        #expect(gem.windows.count == 2)
        #expect(gem.windows[0].windowType == .h5)
        #expect(gem.windows[0].used == 1.0)
        #expect(gem.windows[1].windowType == .d7)
        #expect(gem.windows[1].used == 33.0)

        let thirdParty = try #require(reports.first(where: { $0.accountId == "agy-3p" }))
        #expect(thirdParty.windows.count == 2)
        #expect(thirdParty.windows[0].used == 0)
        #expect(thirdParty.windows[0].resetAt == "")
        #expect(thirdParty.windows[0].resetDate == nil)
    }

    @Test("SQLiteQuotaStore purgeMockData removes mock entries while preserving real entries")
    func purgeMockDataPreservesReal() throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let now = Date()

        let mockReport = QuotaReport(
            machineId: "mac-a",
            accountId: "claude-pro-main",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .mock
        )
        let realReport = QuotaReport(
            machineId: "mac-a",
            accountId: "codex-real",
            accountLabel: "OpenAI Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        try store.ingest(reports: [mockReport, realReport], receivedAt: now)
        #expect(try store.fetchAllAccountLatest().count == 2)

        try store.purgeMockData()
        let remaining = try store.fetchAllAccountLatest()
        #expect(remaining.count == 1)
        #expect(remaining[0].accountId == "codex-real")
    }

    @Test("AppConfig defaults enable real claude, codex, agy adapters")
    func realDefaults() {
        let cfg = AppConfig()
        #expect(cfg.enabledAdapters == ["claude", "codex", "agy"])
        #expect(cfg.pollIntervalSeconds == 120)
    }

    @Test("CodexAdapter tail-reads large session JSONL files without loading entire file")
    func codexTailReadLargeSessionFile() throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-large-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let fillerLine = "{\"type\":\"message\",\"content\":\"" + String(repeating: "x", count: 512) + "\"}\n"
        var largeText = String(repeating: fillerLine, count: 450) // > 220 KB
        largeText += "{\"timestamp\":\"2026-12-18T08:00:00Z\",\"payload\":{\"rate_limits\":{\"primary\":{\"used_percent\":29.5,\"window_minutes\":300,\"resets_at\":1797600000},\"secondary\":{\"used_percent\":41.0,\"window_minutes\":10080,\"resets_at\":1798000000},\"plan_type\":\"pro\"}}}\n"
        try largeText.write(to: tmpFile, atomically: true, encoding: .utf8)

        let tail = try #require(CodexAdapter.readTailUTF8(of: tmpFile, maxBytes: 128 * 1024))
        #expect(tail.utf8.count <= 128 * 1024)

        var parsed: QuotaReport?
        let now = Date()
        for line in tail.split(separator: "\n").reversed() where line.contains("rate_limits") {
            if let data = String(line).data(using: .utf8),
               let report = CodexAdapter.parseSessionRateLimitsLine(data, machineId: "mac-a", accountId: "codex-a", now: now) {
                parsed = report
                break
            }
        }
        let result = try #require(parsed)
        #expect(result.plan == "Pro")
        #expect(result.windows.first(where: { $0.windowType == .h5 })?.used == 29.5)
        #expect(result.windows.first(where: { $0.windowType == .d7 })?.used == 41.0)
    }
}
