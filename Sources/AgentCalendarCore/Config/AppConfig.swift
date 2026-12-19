import Foundation

/// Execution role for the single AgentCalendar binary.
public enum AppRole: String, Codable, Sendable, CaseIterable {
    case allInOne = "all-in-one"
    case hub = "hub"
    case collector = "collector"
}

/// Runtime configuration resolved via:
/// CLI flags > Environment variables > JSON config file > Built-in defaults.
public struct AppConfig: Codable, Sendable, Equatable {
    public var role: AppRole
    public var machineId: String
    public var hubBindHost: String
    public var hubPort: UInt16
    public var hubUrl: String
    public var hubReportToken: String?
    public var databasePath: String
    public var pollIntervalSeconds: Double
    public var offlineThresholdSeconds: Double
    public var enabledAdapters: [String]

    public var isMultiMacSharingEnabled: Bool {
        hubBindHost != "127.0.0.1" && hubBindHost != "localhost"
    }

    enum CodingKeys: String, CodingKey {
        case role
        case machineId = "machine_id"
        case hubBindHost = "hub_bind_host"
        case hubPort = "hub_port"
        case hubUrl = "hub_url"
        case hubReportToken = "hub_report_token"
        case databasePath = "database_path"
        case pollIntervalSeconds = "poll_interval_seconds"
        case offlineThresholdSeconds = "offline_threshold_seconds"
        case enabledAdapters = "enabled_adapters"
    }

    public static let defaultPort: UInt16 = 18920

    public static var defaultConfigFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/agent-calendar/config.json"
    }

    public static var defaultDatabasePath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("AgentCalendar", isDirectory: true)
            .appendingPathComponent("agent_calendar.db")
            .path
    }

    public static func defaultMachineId() -> String {
        let raw = Host.current().localizedName
            ?? ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .unicodeScalars
            .filter { allowed.contains($0) }
        let result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return result.isEmpty ? "macbook-main" : result
    }

    public init(
        role: AppRole = .allInOne,
        machineId: String = AppConfig.defaultMachineId(),
        hubBindHost: String = "127.0.0.1",
        hubPort: UInt16 = AppConfig.defaultPort,
        hubUrl: String = "http://127.0.0.1:\(AppConfig.defaultPort)",
        hubReportToken: String? = nil,
        databasePath: String = AppConfig.defaultDatabasePath,
        pollIntervalSeconds: Double = 120,
        offlineThresholdSeconds: Double = 300,
        enabledAdapters: [String] = ["claude", "codex", "agy"]
    ) {
        self.role = role
        self.machineId = machineId
        self.hubBindHost = hubBindHost
        self.hubPort = hubPort
        self.hubUrl = hubUrl
        self.hubReportToken = hubReportToken
        self.databasePath = databasePath
        self.pollIntervalSeconds = max(5, pollIntervalSeconds)
        self.offlineThresholdSeconds = max(10, offlineThresholdSeconds)
        self.enabledAdapters = enabledAdapters
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let port = try container.decodeIfPresent(UInt16.self, forKey: .hubPort) ?? Self.defaultPort
        self.role = try container.decodeIfPresent(AppRole.self, forKey: .role) ?? .allInOne
        self.machineId = try container.decodeIfPresent(String.self, forKey: .machineId) ?? Self.defaultMachineId()
        self.hubBindHost = try container.decodeIfPresent(String.self, forKey: .hubBindHost) ?? "127.0.0.1"
        self.hubPort = port
        self.hubUrl = try container.decodeIfPresent(String.self, forKey: .hubUrl) ?? "http://127.0.0.1:\(port)"
        self.hubReportToken = try container.decodeIfPresent(String.self, forKey: .hubReportToken)
        let dbRaw = try container.decodeIfPresent(String.self, forKey: .databasePath) ?? Self.defaultDatabasePath
        self.databasePath = Self.expandTilde(dbRaw)
        self.pollIntervalSeconds = max(5, try container.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? 120)
        self.offlineThresholdSeconds = max(10, try container.decodeIfPresent(Double.self, forKey: .offlineThresholdSeconds) ?? 300)
        self.enabledAdapters = try container.decodeIfPresent([String].self, forKey: .enabledAdapters) ?? ["claude", "codex", "agy"]
    }

    /// Loads configuration with precedence: CLI flags > Environment > Config file > Defaults.
    public static func load(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        configFilePath: String? = nil
    ) -> AppConfig {
        let cli = parseCLI(arguments: arguments)
        let resolvedConfigPath = cli["config"]
            ?? environment["AGENT_CALENDAR_CONFIG"]
            ?? configFilePath
            ?? defaultConfigFilePath

        var config = AppConfig()
        var hubUrlExplicitlySet = false

        let expandedConfigPath = expandTilde(resolvedConfigPath)
        if FileManager.default.fileExists(atPath: expandedConfigPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: expandedConfigPath)) {
            if let fileJSON = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               fileJSON["hub_url"] != nil {
                hubUrlExplicitlySet = true
            }
            if let fileConfig = try? JSONDecoder().decode(AppConfig.self, from: data) {
                config = fileConfig
            }
        }

        if let roleStr = environment["AGENT_CALENDAR_ROLE"], let parsed = AppRole(rawValue: roleStr) {
            config.role = parsed
        }
        if let machineId = nonEmpty(environment["AGENT_CALENDAR_MACHINE_ID"]) {
            config.machineId = machineId
        }
        if let bindHost = nonEmpty(environment["AGENT_CALENDAR_HUB_BIND_HOST"]) {
            config.hubBindHost = bindHost
        }
        if let portStr = environment["AGENT_CALENDAR_HUB_PORT"], let port = UInt16(portStr) {
            config.hubPort = port
        }
        if let hubUrl = nonEmpty(environment["AGENT_CALENDAR_HUB_URL"]) {
            config.hubUrl = stripTrailingSlash(hubUrl)
            hubUrlExplicitlySet = true
        }
        if let token = nonEmpty(environment["HUB_REPORT_TOKEN"]) {
            config.hubReportToken = token
        }
        if let dbPath = nonEmpty(environment["AGENT_CALENDAR_DB_PATH"]) {
            config.databasePath = expandTilde(dbPath)
        }
        if let intervalStr = environment["AGENT_CALENDAR_POLL_INTERVAL"], let interval = Double(intervalStr) {
            config.pollIntervalSeconds = max(5, interval)
        }
        if let offlineStr = environment["AGENT_CALENDAR_OFFLINE_SECONDS"], let offline = Double(offlineStr) {
            config.offlineThresholdSeconds = max(10, offline)
        }
        if let adaptersStr = nonEmpty(environment["AGENT_CALENDAR_ADAPTERS"]) {
            config.enabledAdapters = parseAdaptersList(adaptersStr)
        }

        if let roleStr = cli["role"], let parsed = AppRole(rawValue: roleStr) {
            config.role = parsed
        }
        if let machineId = nonEmpty(cli["machine-id"]) {
            config.machineId = machineId
        }
        if let bindHost = nonEmpty(cli["bind"]) {
            config.hubBindHost = bindHost
        }
        if let portStr = cli["port"], let port = UInt16(portStr) {
            config.hubPort = port
        }
        if let hubUrl = nonEmpty(cli["hub-url"]) {
            config.hubUrl = stripTrailingSlash(hubUrl)
            hubUrlExplicitlySet = true
        }
        if let token = nonEmpty(cli["token"]) {
            config.hubReportToken = token
        }
        if let dbPath = nonEmpty(cli["db"]) {
            config.databasePath = expandTilde(dbPath)
        }
        if let intervalStr = cli["interval"], let interval = Double(intervalStr) {
            config.pollIntervalSeconds = max(5, interval)
        }
        if let adaptersStr = nonEmpty(cli["adapters"]) {
            config.enabledAdapters = parseAdaptersList(adaptersStr)
        }

        if config.role == .allInOne && !hubUrlExplicitlySet {
            config.hubUrl = "http://127.0.0.1:\(config.hubPort)"
        } else {
            config.hubUrl = stripTrailingSlash(config.hubUrl)
        }

        return config
    }

    public static func hasExplicitRoleOverride(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if let roleStr = environment["AGENT_CALENDAR_ROLE"], AppRole(rawValue: roleStr) != nil {
            return true
        }
        let cli = parseCLI(arguments: arguments)
        if let roleStr = cli["role"], AppRole(rawValue: roleStr) != nil {
            return true
        }
        return false
    }

    private static func parseCLI(arguments: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg.hasPrefix("--") {
                let rawKey = String(arg.dropFirst(2))
                if let eqIdx = rawKey.firstIndex(of: "=") {
                    let key = String(rawKey[..<eqIdx])
                    let val = String(rawKey[rawKey.index(after: eqIdx)...])
                    result[key] = val
                } else if idx + 1 < arguments.count, !arguments[idx + 1].hasPrefix("--") {
                    result[rawKey] = arguments[idx + 1]
                    idx += 1
                }
            }
            idx += 1
        }
        return result
    }

    private static func parseAdaptersList(_ raw: String) -> [String] {
        let items = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return items.isEmpty ? ["claude", "codex", "agy"] : items
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func stripTrailingSlash(_ value: String) -> String {
        var out = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasSuffix("/") {
            out.removeLast()
        }
        return out
    }

    private static func expandTilde(_ path: String) -> String {
        if path == ":memory:" { return path }
        return NSString(string: path).expandingTildeInPath
    }

    public func save(to path: String = AppConfig.defaultConfigFilePath) throws {
        let expanded = Self.expandTilde(path)
        let url = URL(fileURLWithPath: expanded)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: expanded)
    }
}
