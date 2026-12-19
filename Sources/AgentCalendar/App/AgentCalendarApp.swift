import AppKit
import SwiftUI
import AgentCalendarCore

@MainActor
final class AppRuntimeBootstrap {
    static let shared = AppRuntimeBootstrap()

    private(set) var config: AppConfig = AppConfig()
    private(set) var store: SQLiteQuotaStore?
    private(set) var hubServer: HubHTTPServer?
    private(set) var collector: CollectorScheduler?
    private(set) var viewModel: QuotaViewModel?
    private var started = false

    private init() {}

    func configureAndStart(with config: AppConfig) throws {
        guard !started else { return }
        started = true
        self.config = config

        if config.role == .collector {
            // Joined Mac: launchd runs the background collector; the menu bar app
            // acts as a viewer connected to the primary Mac's Hub.
            let vm = QuotaViewModel(config: config, localCollector: nil)
            self.viewModel = vm
            vm.start()
            print("[AgentCalendar] Menu bar viewer connected to Hub: \(config.hubUrl)")
            return
        }

        let store = try SQLiteQuotaStore(databasePath: config.databasePath)
        self.store = store

        let hubServer = HubHTTPServer(store: store, config: config)
        self.hubServer = hubServer

        let collector = CollectorScheduler(config: config)
        self.collector = collector

        if config.enabledAdapters.contains("mock") {
            collector.seedMockHistoryIfNeeded(into: store, now: Date())
        } else {
            try? store.purgeMockData()
        }

        hubServer.setRefreshHandler { [weak collector] in
            await collector?.triggerNow()
        }

        let vm = QuotaViewModel(config: config, localCollector: collector)
        self.viewModel = vm

        Task.detached {
            do {
                let boundPort = try await hubServer.start()
                print("[AgentCalendar] Embedded Hub listening on http://\(config.hubBindHost):\(boundPort)")
                collector.start()
                await MainActor.run {
                    vm.start()
                }
            } catch {
                fputs("[AgentCalendar] Failed to start embedded Hub: \(error.localizedDescription)\n", stderr)
            }
        }
    }

    func shutdown() {
        viewModel?.stop()
        collector?.stop()
        hubServer?.stop()
    }

    @discardableResult
    func setHubSharing(enabled: Bool) async throws -> AppConfig {
        guard let store else {
            throw NSError(domain: "AgentCalendar", code: 1, userInfo: [NSLocalizedDescriptionKey: "Hub 存储尚未初始化"])
        }

        let updatedConfig = enabled
            ? try MultiMacManager.enableHubSharing(currentConfig: config)
            : try MultiMacManager.disableHubSharing(currentConfig: config)
        self.config = updatedConfig

        collector?.stop()
        hubServer?.stop()

        // Allow kernel brief time to release bound port before re-binding.
        try? await Task.sleep(nanoseconds: 150_000_000)

        let newHub = HubHTTPServer(store: store, config: updatedConfig)
        let newCollector = CollectorScheduler(config: updatedConfig)
        newHub.setRefreshHandler { [weak newCollector] in
            await newCollector?.triggerNow()
        }

        _ = try await newHub.start()
        self.hubServer = newHub
        self.collector = newCollector

        newCollector.start()
        viewModel?.reconfigure(config: updatedConfig, localCollector: newCollector)
        print("[AgentCalendar] Rebound Hub on http://\(updatedConfig.hubBindHost):\(updatedConfig.hubPort)")
        return updatedConfig
    }

    @discardableResult
    func leaveJoinedHub() async throws -> AppConfig {
        let plistPath = MultiMacManager.defaultCollectorLaunchAgentPath()
        let uid = getuid()
        _ = Self.runLaunchctl(["bootout", "gui/\(uid)", plistPath])
        _ = Self.runLaunchctl(["unload", "-w", plistPath])
        if FileManager.default.fileExists(atPath: plistPath) {
            try? FileManager.default.removeItem(atPath: plistPath)
        }

        var updated = config
        updated.role = .allInOne
        updated.hubBindHost = "127.0.0.1"
        updated.hubUrl = "http://127.0.0.1:\(updated.hubPort)"
        try updated.save(to: AppConfig.defaultConfigFilePath)
        self.config = updated

        collector?.stop()
        hubServer?.stop()
        try? await Task.sleep(nanoseconds: 150_000_000)

        let activeStore = try store ?? SQLiteQuotaStore(databasePath: updated.databasePath)
        self.store = activeStore

        let newHub = HubHTTPServer(store: activeStore, config: updated)
        let newCollector = CollectorScheduler(config: updated)
        newHub.setRefreshHandler { [weak newCollector] in
            await newCollector?.triggerNow()
        }
        if updated.enabledAdapters.contains("mock") {
            newCollector.seedMockHistoryIfNeeded(into: activeStore, now: Date())
        } else {
            try? activeStore.purgeMockData()
        }

        _ = try await newHub.start()
        self.hubServer = newHub
        self.collector = newCollector

        newCollector.start()
        viewModel?.reconfigure(config: updated, localCollector: newCollector)
        print("[AgentCalendar] Left joined Hub and switched to standalone all-in-one mode")
        return updated
    }

    private static func runLaunchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}

@MainActor
final class AgentCalendarAppDelegate: NSObject, NSApplicationDelegate {
    private var workspaceObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepNames: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification
        ]
        for name in sleepNames {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    AppRuntimeBootstrap.shared.collector?.pause()
                }
            }
            workspaceObservers.append(token)
        }

        let wakeNames: [Notification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in wakeNames {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    AppRuntimeBootstrap.shared.collector?.resume(triggerImmediately: true)
                }
            }
            workspaceObservers.append(token)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
        AppRuntimeBootstrap.shared.shutdown()
    }
}

struct AgentCalendarMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AgentCalendarAppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            Group {
                if let vm = AppRuntimeBootstrap.shared.viewModel {
                    PopoverRootView(viewModel: vm)
                } else {
                    Text("正在初始化 AgentCalendar...")
                        .padding()
                }
            }
            // Dark-only palette: keep the popover dark regardless of system appearance.
            .environment(\.colorScheme, .dark)
        } label: {
            if let vm = AppRuntimeBootstrap.shared.viewModel {
                MenuBarLabelView(viewModel: vm)
            } else {
                MenuBarLabelView(items: [])
            }
        }
        .menuBarExtraStyle(.window)
    }
}
