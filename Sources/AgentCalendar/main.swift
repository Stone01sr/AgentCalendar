import Darwin
import Dispatch
import Foundation
import AgentCalendarCore

func resolveExecutablePath() -> String {
    if let bundleExe = Bundle.main.executablePath,
       FileManager.default.isExecutableFile(atPath: bundleExe) {
        // Resolve symlinks (e.g. Homebrew's `agentcalendar` shim) so launchd plists point at the real bundle binary.
        return URL(fileURLWithPath: bundleExe).resolvingSymlinksInPath().standardizedFileURL.path
    }
    let arg0 = CommandLine.arguments.first ?? "/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar"
    if arg0.hasPrefix("/") {
        return URL(fileURLWithPath: arg0).resolvingSymlinksInPath().standardizedFileURL.path
    }
    let cwd = FileManager.default.currentDirectoryPath
    return URL(fileURLWithPath: arg0, relativeTo: URL(fileURLWithPath: cwd)).standardizedFileURL.path
}

@discardableResult
func runSyncCommand(_ executable: String, _ arguments: [String]) -> (code: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    proc.standardInput = FileHandle.nullDevice
    do {
        try proc.run()
        proc.waitUntilExit()
        let out = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (proc.terminationStatus, out, err)
    } catch {
        return (-1, "", error.localizedDescription)
    }
}

func probeHubHealth(hubUrl: String) -> Bool {
    guard let url = URL(string: "\(hubUrl)/health") else { return false }
    let sem = DispatchSemaphore(value: 0)
    let box = BoolBox()
    var req = URLRequest(url: url)
    req.timeoutInterval = 3
    URLSession.shared.dataTask(with: req) { _, response, _ in
        if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            box.set(true)
        }
        sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 3.5)
    return box.get()
}

final class BoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var val = false
    func set(_ newVal: Bool) { lock.withLock { val = newVal } }
    func get() -> Bool { lock.withLock { val } }
}

func printUsage() {
    let exe = resolveExecutablePath()
    print("""
    AgentCalendar — macOS 菜单栏多 AI Agent 额度监控

    用法:
      \(exe)                              启动菜单栏应用 (默认 all-in-one)
      \(exe) host                         开启本机接收模式并输出加入口令
      \(exe) join --hub <URL> --token <T> 加入主 Mac，自动写入配置并后台常驻上报
      \(exe) restart                      重启本机后台采集服务
      \(exe) unjoin                       卸载本机后台采集服务并恢复单机配置

    高级参数:
      --role <all-in-one|hub|collector>
      --bind <host>   --port <port>   --hub-url <url>   --token <token>
      --machine-id <id>   --interval <seconds>   --adapters <claude,codex,agy|mock>
    """)
}

let firstArg = CommandLine.arguments.dropFirst().first

switch firstArg {
case "--help", "-h", "help":
    printUsage()
    exit(0)

case "host":
    do {
        let current = AppConfig.load()
        let updated = try MultiMacManager.enableHubSharing(currentConfig: current)
        let addrs = MultiMacManager.detectLocalHostAddresses()
        let preferredIP = addrs.first?.ip ?? "127.0.0.1"
        let cmd = MultiMacManager.buildJoinCommand(
            hostIP: preferredIP,
            port: updated.hubPort,
            token: updated.hubReportToken ?? ""
        )
        print("[AgentCalendar] 已开启多台 Mac 接收模式 (0.0.0.0:\(updated.hubPort))")
        print("在第二台 Mac 上运行以下命令即可自动加入并后台上报：")
        print("  \(cmd)")
        exit(0)
    } catch {
        fputs("[AgentCalendar] 开启多机接收失败: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "join":
    do {
        let joinArgs = Array(CommandLine.arguments.dropFirst(2))
        let options = try MultiMacManager.parseJoinArguments(joinArgs)
        let config = AppConfig(
            role: .collector,
            machineId: options.machineId,
            hubBindHost: "127.0.0.1",
            hubPort: AppConfig.defaultPort,
            hubUrl: options.hubUrl,
            hubReportToken: options.token,
            databasePath: AppConfig.defaultDatabasePath,
            pollIntervalSeconds: options.intervalSeconds,
            offlineThresholdSeconds: 300,
            enabledAdapters: options.adapters
        )
        try config.save(to: options.configPath)

        print("✓ 已写入采集配置: \(options.configPath)")
        print("  - 本机 ID: \(options.machineId)")
        print("  - 上报目标: \(options.hubUrl)")
        print("  - 采集器: \(options.adapters.joined(separator: ", ")) (每 \(Int(options.intervalSeconds))s)")

        let reachable = probeHubHealth(hubUrl: options.hubUrl)
        if reachable {
            print("✓ 主 Mac Hub 连通性检查通过")
        } else {
            print("! 暂未连上主 Mac (\(options.hubUrl)/health)，请确认主 Mac 已开启多机接收且防火墙放行；后台服务仍会持续重试")
        }

        let exe = resolveExecutablePath()
        if options.installLaunchAgent {
            let plistPath = MultiMacManager.defaultCollectorLaunchAgentPath()
            let logDir = MultiMacManager.defaultCollectorLogDirectory()
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: plistPath).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: logDir),
                withIntermediateDirectories: true
            )

            let plistContent = MultiMacManager.renderCollectorLaunchAgentPlist(
                executablePath: exe,
                configPath: options.configPath,
                logDirectory: logDir
            )
            try plistContent.write(to: URL(fileURLWithPath: plistPath), atomically: true, encoding: .utf8)

            let uid = getuid()
            let domain = "gui/\(uid)"
            _ = runSyncCommand("/bin/launchctl", ["bootout", domain, plistPath])
            let bootRes = runSyncCommand("/bin/launchctl", ["bootstrap", domain, plistPath])
            if bootRes.code != 0 {
                let loadRes = runSyncCommand("/bin/launchctl", ["load", "-w", plistPath])
                if loadRes.code != 0 {
                    fputs("警告: launchctl 加载失败 (\(loadRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))\n", stderr)
                }
            }
            print("✓ 已安装并启动开机后台常驻: \(plistPath)")
            print("  日志目录: \(logDir)")
            print("  如需重启后台采集: \(exe) restart")
            print("  如需停止并退出汇总: \(exe) unjoin")
        }
        exit(0)
    } catch {
        fputs("加入失败: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "restart":
    let plistPath = MultiMacManager.defaultCollectorLaunchAgentPath()
    guard FileManager.default.fileExists(atPath: plistPath) else {
        fputs("重启失败: 未找到已安装的后台采集服务 (\(plistPath))，请先运行 join 加入主 Mac\n", stderr)
        exit(1)
    }

    let uid = getuid()
    let domain = "gui/\(uid)"
    let serviceTarget = "\(domain)/\(MultiMacManager.collectorLaunchAgentLabel)"
    let kickstartRes = runSyncCommand("/bin/launchctl", ["kickstart", "-k", serviceTarget])
    if kickstartRes.code != 0 {
        _ = runSyncCommand("/bin/launchctl", ["bootout", domain, plistPath])
        let bootRes = runSyncCommand("/bin/launchctl", ["bootstrap", domain, plistPath])
        if bootRes.code != 0 {
            _ = runSyncCommand("/bin/launchctl", ["unload", "-w", plistPath])
            let loadRes = runSyncCommand("/bin/launchctl", ["load", "-w", plistPath])
            if loadRes.code != 0 {
                let err = loadRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                fputs("重启失败: launchctl 启动失败\(err.isEmpty ? "" : " (\(err))")\n", stderr)
                exit(1)
            }
        }
    }

    print("✓ 已重启后台采集服务 (\(MultiMacManager.collectorLaunchAgentLabel))")
    if FileManager.default.fileExists(atPath: AppConfig.defaultConfigFilePath) {
        let current = AppConfig.load()
        if current.role == .collector {
            let reachable = probeHubHealth(hubUrl: current.hubUrl)
            if reachable {
                print("✓ 主 Mac Hub 连通性检查通过 (\(current.hubUrl))")
            } else {
                print("! 暂未连上主 Mac (\(current.hubUrl)/health)，后台服务将继续自动重试")
            }
        }
    }
    exit(0)

case "unjoin":
    let plistPath = MultiMacManager.defaultCollectorLaunchAgentPath()
    let uid = getuid()
    _ = runSyncCommand("/bin/launchctl", ["bootout", "gui/\(uid)", plistPath])
    _ = runSyncCommand("/bin/launchctl", ["unload", "-w", plistPath])
    if FileManager.default.fileExists(atPath: plistPath) {
        try? FileManager.default.removeItem(atPath: plistPath)
    }
    if FileManager.default.fileExists(atPath: AppConfig.defaultConfigFilePath) {
        var current = AppConfig.load()
        if current.role == .collector {
            current.role = .allInOne
            current.hubUrl = "http://127.0.0.1:\(current.hubPort)"
            try? current.save(to: AppConfig.defaultConfigFilePath)
        }
    }
    print("✓ 已停止并移除后台采集服务 (\(plistPath))")
    exit(0)

default:
    break
}

let config = AppConfig.load()
let explicitRole = AppConfig.hasExplicitRoleOverride()

switch config.role {
case .hub:
    do {
        let store = try SQLiteQuotaStore(databasePath: config.databasePath)
        let server = HubHTTPServer(store: store, config: config)
        let semaphore = DispatchSemaphore(value: 0)
        var startupError: Error?

        Task.detached {
            do {
                let port = try await server.start()
                print("[AgentCalendar Hub] Listening on http://\(config.hubBindHost):\(port)")
                print("[AgentCalendar Hub] SQLite DB: \(config.databasePath)")
                if let token = config.hubReportToken, !token.isEmpty {
                    print("[AgentCalendar Hub] Bearer token auth: ENABLED")
                } else {
                    print("[AgentCalendar Hub] Bearer token auth: DISABLED")
                }
            } catch {
                startupError = error
            }
            semaphore.signal()
        }
        semaphore.wait()

        if let startupError {
            fputs("[AgentCalendar Hub] Fatal error: \(startupError.localizedDescription)\n", stderr)
            exit(1)
        }
        dispatchMain()
    } catch {
        fputs("[AgentCalendar Hub] Failed to initialize store: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case .collector:
    if explicitRole {
        let collector = CollectorScheduler(config: config)
        print("[AgentCalendar Collector] Machine ID: \(config.machineId)")
        print("[AgentCalendar Collector] Reporting to: \(config.hubUrl)/api/v1/quotas/report")
        print("[AgentCalendar Collector] Adapters: \(config.enabledAdapters.joined(separator: ", ")) | Interval: \(Int(config.pollIntervalSeconds))s")
        collector.start()
        dispatchMain()
    } else {
        // User launched the .app directly on a joined Mac: open the menu bar UI
        // connected to the remote Hub instead of spawning a headless collector.
        do {
            try MainActor.assumeIsolated {
                try AppRuntimeBootstrap.shared.configureAndStart(with: config)
            }
            AgentCalendarMenuBarApp.main()
        } catch {
            fputs("[AgentCalendar] Failed to launch joined viewer mode: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

case .allInOne:
    do {
        try MainActor.assumeIsolated {
            try AppRuntimeBootstrap.shared.configureAndStart(with: config)
        }
        AgentCalendarMenuBarApp.main()
    } catch {
        fputs("[AgentCalendar] Failed to launch all-in-one mode: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}
