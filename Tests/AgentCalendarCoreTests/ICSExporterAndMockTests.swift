import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("ICSExporter, MockAdapter & Config Tests")
struct ICSExporterAndMockTests {
    @Test("MockAdapter emits claude, codex, agy reports and historical seed")
    func mockAdapterOutput() async throws {
        let adapter = MockAdapter()
        let now = Date()
        let seeds = adapter.generateHistoricalSeedReports(machineId: "mac-test", now: now)
        let live = try await adapter.collect(machineId: "mac-test", now: now)

        #expect(!seeds.isEmpty)
        #expect(live.count == 3)
        #expect(Set(live.map(\.provider)) == Set([.claude, .codex, .agy]))
        #expect(live.allSatisfy { $0.source == .mock && $0.status == .ok })
    }

    @Test("ICSExporter generates valid VCALENDAR events for reset windows")
    func icsExportFormat() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let adapter = MockAdapter()
        let reports = adapter.generateHistoricalSeedReports(machineId: "mac-test", now: now)
        try store.ingest(reports: reports, receivedAt: now)
        let agg = try QuotaAggregator.aggregate(store: store, now: now)

        let ics = ICSExporter.generate(from: agg, now: now)
        #expect(ics.contains("BEGIN:VCALENDAR"))
        #expect(ics.contains("BEGIN:VEVENT"))
        #expect(ics.contains("SUMMARY:"))
        #expect(ics.contains("END:VCALENDAR"))
    }

    @Test("AppConfig resolves precedence CLI > Env > File > Defaults")
    func configPrecedence() throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("ac-config-\(UUID().uuidString).json")
        let fileJSON = """
        {
          "role": "hub",
          "machine_id": "from-file",
          "hub_port": 19001,
          "enabled_adapters": ["claude"]
        }
        """
        try fileJSON.write(to: tmpFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let config = AppConfig.load(
            arguments: ["AgentCalendar", "--role", "collector", "--port", "19003"],
            environment: [
                "AGENT_CALENDAR_ROLE": "hub",
                "AGENT_CALENDAR_MACHINE_ID": "from-env",
                "HUB_REPORT_TOKEN": "tok-env",
                "AGENT_CALENDAR_ADAPTERS": "codex,agy"
            ],
            configFilePath: tmpFile.path
        )

        #expect(config.role == .collector)
        #expect(config.machineId == "from-env")
        #expect(config.hubPort == 19003)
        #expect(config.hubReportToken == "tok-env")
        #expect(config.enabledAdapters == ["codex", "agy"])
    }
}
