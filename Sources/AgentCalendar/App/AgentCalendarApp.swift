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
}

@MainActor
final class AgentCalendarAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppRuntimeBootstrap.shared.shutdown()
    }
}

struct AgentCalendarMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AgentCalendarAppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            if let vm = AppRuntimeBootstrap.shared.viewModel {
                PopoverRootView(viewModel: vm)
            } else {
                Text("正在初始化 AgentCalendar...")
                    .padding()
            }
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
