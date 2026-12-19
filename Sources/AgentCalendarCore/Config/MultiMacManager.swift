import Darwin
import Foundation
import Security

public enum MultiMacError: Error, LocalizedError {
    case missingHubURL
    case missingToken
    case invalidHubURL(String)

    public var errorDescription: String? {
        switch self {
        case .missingHubURL:
            return "缺少 --hub 参数（例如 --hub http://100.64.0.12:18920）"
        case .missingToken:
            return "缺少 --token 参数"
        case .invalidHubURL(let raw):
            return "无效的 Hub 地址: \(raw)"
        }
    }
}

public enum MultiMacManager {
    public static let collectorLaunchAgentLabel = "com.agentcalendar.collector"

    public struct DetectedHostAddress: Sendable, Equatable, Identifiable {
        public var id: String { "\(interfaceName)-\(ip)" }
        public let ip: String
        public let label: String
        public let interfaceName: String
        public let isTailscale: Bool

        public init(ip: String, label: String, interfaceName: String, isTailscale: Bool) {
            self.ip = ip
            self.label = label
            self.interfaceName = interfaceName
            self.isTailscale = isTailscale
        }
    }

    public struct JoinOptions: Sendable, Equatable {
        public let hubUrl: String
        public let token: String
        public let machineId: String
        public let intervalSeconds: Double
        public let adapters: [String]
        public let installLaunchAgent: Bool
        public let configPath: String

        public init(
            hubUrl: String,
            token: String,
            machineId: String,
            intervalSeconds: Double,
            adapters: [String],
            installLaunchAgent: Bool,
            configPath: String
        ) {
            self.hubUrl = hubUrl
            self.token = token
            self.machineId = machineId
            self.intervalSeconds = intervalSeconds
            self.adapters = adapters
            self.installLaunchAgent = installLaunchAgent
            self.configPath = configPath
        }
    }

    public static func generateSecureToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let rc = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if rc != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return "ac_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Detects active non-loopback IPv4 addresses, prioritizing Tailscale CGNAT (`100.64.0.0/10`)
    /// ahead of LAN / private addresses.
    public static func detectLocalHostAddresses() -> [DetectedHostAddress] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [DetectedHostAddress] = []
        var seenIPs: Set<String> = []

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }

            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let sa = ptr.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var sin = sockaddr_in()
            memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addrCopy = sin.sin_addr
            guard inet_ntop(AF_INET, &addrCopy, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }

            let ip = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), !seenIPs.contains(ip) else {
                continue
            }
            seenIPs.insert(ip)

            let iface = ptr.pointee.ifa_name.map { String(cString: $0) } ?? "unknown"
            let hostOrderIP = UInt32(bigEndian: sin.sin_addr.s_addr)
            let isTailscale = isTailscaleCGNAT(hostOrderIP) || (iface.hasPrefix("utun") && ip.hasPrefix("100."))
            let label = isTailscale ? "Tailscale" : "局域网"

            results.append(DetectedHostAddress(
                ip: ip,
                label: label,
                interfaceName: iface,
                isTailscale: isTailscale
            ))
        }

        results.sort { lhs, rhs in
            if lhs.isTailscale != rhs.isTailscale {
                return lhs.isTailscale && !rhs.isTailscale
            }
            if lhs.interfaceName != rhs.interfaceName {
                return lhs.interfaceName < rhs.interfaceName
            }
            return lhs.ip < rhs.ip
        }

        return results
    }

    private static func isTailscaleCGNAT(_ hostOrderIPv4: UInt32) -> Bool {
        // 100.64.0.0/10 => 0x64400000 ..< 0x64800000
        return (hostOrderIPv4 & 0xFFC0_0000) == 0x6440_0000
    }

    public static func enableHubSharing(
        currentConfig: AppConfig,
        configPath: String = AppConfig.defaultConfigFilePath
    ) throws -> AppConfig {
        var updated = currentConfig
        updated.role = .allInOne
        updated.hubBindHost = "0.0.0.0"
        if let existing = updated.hubReportToken?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            updated.hubReportToken = existing
        } else {
            updated.hubReportToken = generateSecureToken()
        }
        updated.hubUrl = "http://127.0.0.1:\(updated.hubPort)"
        try updated.save(to: configPath)
        return updated
    }

    public static func disableHubSharing(
        currentConfig: AppConfig,
        configPath: String = AppConfig.defaultConfigFilePath
    ) throws -> AppConfig {
        var updated = currentConfig
        updated.role = .allInOne
        updated.hubBindHost = "127.0.0.1"
        updated.hubUrl = "http://127.0.0.1:\(updated.hubPort)"
        try updated.save(to: configPath)
        return updated
    }

    public static func buildJoinCommand(
        hostIP: String,
        port: UInt16,
        token: String,
        executablePath: String = "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
    ) -> String {
        let quotedExe = executablePath.contains(" ") ? "\"\(executablePath)\"" : executablePath
        return "\(quotedExe) join --hub http://\(hostIP):\(port) --token \(token)"
    }

    public static func buildRestartCommand(
        executablePath: String = "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
    ) -> String {
        let quotedExe = executablePath.contains(" ") ? "\"\(executablePath)\"" : executablePath
        return "\(quotedExe) restart"
    }

    public static func buildUnjoinCommand(
        executablePath: String = "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
    ) -> String {
        let quotedExe = executablePath.contains(" ") ? "\"\(executablePath)\"" : executablePath
        return "\(quotedExe) unjoin"
    }

    public static func parseJoinArguments(_ args: [String]) throws -> JoinOptions {
        var hubUrl: String?
        var token: String?
        var machineId = AppConfig.defaultMachineId()
        var interval: Double = 120
        var adapters = ["claude", "codex", "agy"]
        var installLaunchAgent = true
        var configPath = AppConfig.defaultConfigFilePath

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--hub", "--hub-url":
                if idx + 1 < args.count {
                    hubUrl = args[idx + 1]
                    idx += 1
                }
            case "--token":
                if idx + 1 < args.count {
                    token = args[idx + 1]
                    idx += 1
                }
            case "--machine-id":
                if idx + 1 < args.count {
                    machineId = args[idx + 1]
                    idx += 1
                }
            case "--interval":
                if idx + 1 < args.count, let val = Double(args[idx + 1]) {
                    interval = max(5, val)
                    idx += 1
                }
            case "--adapters":
                if idx + 1 < args.count {
                    let items = args[idx + 1]
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                        .filter { !$0.isEmpty }
                    if !items.isEmpty { adapters = items }
                    idx += 1
                }
            case "--config":
                if idx + 1 < args.count {
                    configPath = NSString(string: args[idx + 1]).expandingTildeInPath
                    idx += 1
                }
            case "--no-launchd":
                installLaunchAgent = false
            default:
                if arg.hasPrefix("--hub=") {
                    hubUrl = String(arg.dropFirst("--hub=".count))
                } else if arg.hasPrefix("--hub-url=") {
                    hubUrl = String(arg.dropFirst("--hub-url=".count))
                } else if arg.hasPrefix("--token=") {
                    token = String(arg.dropFirst("--token=".count))
                } else if arg.hasPrefix("--machine-id=") {
                    machineId = String(arg.dropFirst("--machine-id=".count))
                } else if arg.hasPrefix("--config=") {
                    configPath = NSString(string: String(arg.dropFirst("--config=".count))).expandingTildeInPath
                } else if (arg.hasPrefix("http://") || arg.hasPrefix("https://")), hubUrl == nil {
                    hubUrl = arg
                }
            }
            idx += 1
        }

        guard var cleanHub = hubUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanHub.isEmpty else {
            throw MultiMacError.missingHubURL
        }
        while cleanHub.hasSuffix("/") {
            cleanHub.removeLast()
        }
        guard let parsed = URL(string: cleanHub), let scheme = parsed.scheme, ["http", "https"].contains(scheme.lowercased()), parsed.host != nil else {
            throw MultiMacError.invalidHubURL(cleanHub)
        }

        guard let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanToken.isEmpty else {
            throw MultiMacError.missingToken
        }

        return JoinOptions(
            hubUrl: cleanHub,
            token: cleanToken,
            machineId: machineId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppConfig.defaultMachineId() : machineId,
            intervalSeconds: interval,
            adapters: adapters,
            installLaunchAgent: installLaunchAgent,
            configPath: configPath
        )
    }

    public static func defaultCollectorLaunchAgentPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/LaunchAgents/com.agentcalendar.collector.plist"
    }

    public static func defaultCollectorLogDirectory() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Logs/AgentCalendar"
    }

    public static func renderCollectorLaunchAgentPlist(
        executablePath: String,
        configPath: String,
        logDirectory: String
    ) -> String {
        let outLog = "\(logDirectory)/collector.out.log"
        let errLog = "\(logDirectory)/collector.err.log"
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(collectorLaunchAgentLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(xmlEscape(executablePath))</string>
            <string>--role</string>
            <string>collector</string>
            <string>--config</string>
            <string>\(xmlEscape(configPath))</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <true/>
          <key>StandardOutPath</key>
          <string>\(xmlEscape(outLog))</string>
          <key>StandardErrorPath</key>
          <string>\(xmlEscape(errLog))</string>
        </dict>
        </plist>
        """
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
