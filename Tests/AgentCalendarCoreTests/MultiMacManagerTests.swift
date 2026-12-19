import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("MultiMacManager & Config Save Tests")
struct MultiMacManagerTests {
    @Test("generateSecureToken returns ac_ prefix and 32 hex chars")
    func secureTokenFormat() {
        let t1 = MultiMacManager.generateSecureToken()
        let t2 = MultiMacManager.generateSecureToken()
        #expect(t1.hasPrefix("ac_"))
        #expect(t1.count == 35)
        #expect(t1 != t2)
    }

    @Test("AppConfig.save round-trips JSON and sets 0600 permissions")
    func configSaveAndPermissions() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ac-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cfgPath = tmpDir.appendingPathComponent("config.json").path

        let original = AppConfig(
            role: .collector,
            machineId: "mac-mini-test",
            hubBindHost: "127.0.0.1",
            hubPort: 18920,
            hubUrl: "http://100.64.0.12:18920",
            hubReportToken: "ac_testsecret",
            pollIntervalSeconds: 90,
            enabledAdapters: ["claude", "codex"]
        )
        try original.save(to: cfgPath)

        let loaded = AppConfig.load(arguments: ["AgentCalendar"], environment: [:], configFilePath: cfgPath)
        #expect(loaded.role == .collector)
        #expect(loaded.machineId == "mac-mini-test")
        #expect(loaded.hubUrl == "http://100.64.0.12:18920")
        #expect(loaded.hubReportToken == "ac_testsecret")
        #expect(loaded.pollIntervalSeconds == 90)
        #expect(loaded.enabledAdapters == ["claude", "codex"])

        let attrs = try FileManager.default.attributesOfItem(atPath: cfgPath)
        let perms = attrs[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    @Test("enableHubSharing and disableHubSharing toggle bind host and preserve token")
    func enableAndDisableSharing() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ac-share-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cfgPath = tmpDir.appendingPathComponent("config.json").path

        let base = AppConfig()
        let enabled1 = try MultiMacManager.enableHubSharing(currentConfig: base, configPath: cfgPath)
        #expect(enabled1.hubBindHost == "0.0.0.0")
        #expect(enabled1.hubReportToken?.hasPrefix("ac_") == true)

        let enabled2 = try MultiMacManager.enableHubSharing(currentConfig: enabled1, configPath: cfgPath)
        #expect(enabled2.hubReportToken == enabled1.hubReportToken)

        let disabled = try MultiMacManager.disableHubSharing(currentConfig: enabled2, configPath: cfgPath)
        #expect(disabled.hubBindHost == "127.0.0.1")
        #expect(disabled.hubReportToken == enabled1.hubReportToken)
    }

    @Test("parseJoinArguments parses flags, positional URL, and --no-launchd")
    func parseJoinArgs() throws {
        let opts = try MultiMacManager.parseJoinArguments([
            "http://100.64.0.12:18920/",
            "--token", "ac_123456",
            "--machine-id", "office-mini",
            "--interval", "60",
            "--adapters", "claude,agy",
            "--no-launchd"
        ])
        #expect(opts.hubUrl == "http://100.64.0.12:18920")
        #expect(opts.token == "ac_123456")
        #expect(opts.machineId == "office-mini")
        #expect(opts.intervalSeconds == 60)
        #expect(opts.adapters == ["claude", "agy"])
        #expect(opts.installLaunchAgent == false)
    }

    @Test("buildJoinCommand, buildRestartCommand, buildUnjoinCommand, and renderCollectorLaunchAgentPlist format cleanly")
    func joinCommandAndPlist() {
        let cmd = MultiMacManager.buildJoinCommand(
            hostIP: "100.64.0.12",
            port: 18920,
            token: "ac_abc",
            executablePath: "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
        )
        #expect(cmd == "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar join --hub http://100.64.0.12:18920 --token ac_abc")

        let restartCmd = MultiMacManager.buildRestartCommand(
            executablePath: "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
        )
        #expect(restartCmd == "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar restart")

        let unjoinCmd = MultiMacManager.buildUnjoinCommand(
            executablePath: "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
        )
        #expect(unjoinCmd == "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar unjoin")

        let spacedRestartCmd = MultiMacManager.buildRestartCommand(
            executablePath: "/Applications/My Apps/AgentCalendar"
        )
        #expect(spacedRestartCmd == "\"/Applications/My Apps/AgentCalendar\" restart")

        let spacedUnjoinCmd = MultiMacManager.buildUnjoinCommand(
            executablePath: "/Applications/My Apps/AgentCalendar"
        )
        #expect(spacedUnjoinCmd == "\"/Applications/My Apps/AgentCalendar\" unjoin")

        let plist = MultiMacManager.renderCollectorLaunchAgentPlist(
            executablePath: "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar",
            configPath: "/Users/test/.config/agent-calendar/config.json",
            logDirectory: "/Users/test/Library/Logs/AgentCalendar"
        )
        #expect(plist.contains("<string>com.agentcalendar.collector</string>"))
        #expect(plist.contains("<string>collector</string>"))
        #expect(plist.contains("<true/>"))
    }

    @Test("Explicit role override detection distinguishes launchd collector from direct app launch")
    func explicitRoleOverrideDetection() {
        #expect(!AppConfig.hasExplicitRoleOverride(arguments: ["AgentCalendar"], environment: [:]))
        #expect(AppConfig.hasExplicitRoleOverride(arguments: ["AgentCalendar", "--role", "collector"], environment: [:]))
        #expect(AppConfig.hasExplicitRoleOverride(arguments: ["AgentCalendar", "--role=collector"], environment: [:]))
        #expect(AppConfig.hasExplicitRoleOverride(arguments: ["AgentCalendar"], environment: ["AGENT_CALENDAR_ROLE": "collector"]))
        #expect(!AppConfig.hasExplicitRoleOverride(arguments: ["AgentCalendar", "--role", "invalid"], environment: [:]))
    }
}
