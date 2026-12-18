import Dispatch
import Foundation
import AgentCalendarCore

let config = AppConfig.load()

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
    let collector = CollectorScheduler(config: config)
    print("[AgentCalendar Collector] Machine ID: \(config.machineId)")
    print("[AgentCalendar Collector] Reporting to: \(config.hubUrl)/api/v1/quotas/report")
    print("[AgentCalendar Collector] Adapters: \(config.enabledAdapters.joined(separator: ", ")) | Interval: \(Int(config.pollIntervalSeconds))s")
    collector.start()
    dispatchMain()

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
