import Foundation

/// Simulates realistic quota fluctuations, rolling countdowns, and historical cycles
/// for `claude`, `codex`, and `agy` so the Menu Bar UI works out-of-the-box.
public final class MockAdapter: QuotaAdapter, @unchecked Sendable {
    public let adapterName = "mock"
    public let defaultProvider: Provider? = nil

    private struct AccountState {
        let accountId: String
        let accountLabel: String
        let provider: Provider
        let plan: String
        var used5h: Double
        var reset5h: Date
        var used7d: Double
        var reset7d: Date
        var costUsdToday: Double
    }

    private let lock = NSLock()
    private var states: [AccountState] = []
    private var initialized = false

    public init() {}

    public func collect(machineId: String, now: Date) async throws -> [QuotaReport] {
        let fetchedAt = ISO8601Helper.formatFractional(now)

        return lock.withLock {
            ensureInitialized(now: now)
            var reports: [QuotaReport] = []

            for idx in states.indices {
                // Roll expired windows forward
                while states[idx].reset5h <= now {
                    states[idx].reset5h = states[idx].reset5h.addingTimeInterval(WindowType.h5.durationSeconds)
                    states[idx].used5h = Double.random(in: 5...14)
                }
                while states[idx].reset7d <= now {
                    states[idx].reset7d = states[idx].reset7d.addingTimeInterval(WindowType.d7.durationSeconds)
                    states[idx].used7d = Double.random(in: 4...12)
                }

                // Gentle realistic fluctuation
                let delta5h = Double(Int.random(in: -2...3))
                states[idx].used5h = min(98, max(5, states[idx].used5h + delta5h))
                if delta5h > 0 {
                    states[idx].used7d = min(98, max(5, states[idx].used7d + 0.5))
                    states[idx].costUsdToday += Double.random(in: 0.04...0.28)
                }

                let state = states[idx]
                let w5h = QuotaWindow(
                    windowType: .h5,
                    used: (state.used5h * 10).rounded() / 10,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(state.reset5h)
                )
                let w7d = QuotaWindow(
                    windowType: .d7,
                    used: (state.used7d * 10).rounded() / 10,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(state.reset7d)
                )

                reports.append(QuotaReport(
                    machineId: machineId,
                    accountId: state.accountId,
                    accountLabel: state.accountLabel,
                    provider: state.provider,
                    plan: state.plan,
                    status: .ok,
                    errorMessage: nil,
                    windows: [w5h, w7d],
                    costUsdToday: (state.costUsdToday * 100).rounded() / 100,
                    fetchedAt: fetchedAt,
                    source: .mock
                ))
            }

            return reports
        }
    }

    /// Generates past 5h and 7d cycle snapshots so first launch shows a rich timeline
    /// matching `design.html`.
    public func generateHistoricalSeedReports(machineId: String, now: Date) -> [QuotaReport] {
        lock.withLock {
            ensureInitialized(now: now)
            var seedReports: [QuotaReport] = []

            let past5hPresets: [[Double]] = [
                [45, 68, 31, 89, 92], // claude
                [38, 72, 19, 64, 56], // codex
                [27, 49, 81, 35, 41]  // agy
            ]
            let past7dPresets: [[Double]] = [
                [54, 79, 88], // claude
                [42, 61, 68], // codex
                [36, 52, 74]  // agy
            ]

            for (idx, state) in states.enumerated() {
                let h5Values = past5hPresets[idx % past5hPresets.count]
                for (offsetIdx, pct) in h5Values.enumerated() {
                    let cyclesBack = h5Values.count - offsetIdx
                    let resetDate = state.reset5h.addingTimeInterval(-Double(cyclesBack) * WindowType.h5.durationSeconds)
                    let fetchDate = resetDate.addingTimeInterval(-300)
                    seedReports.append(QuotaReport(
                        machineId: machineId,
                        accountId: state.accountId,
                        accountLabel: state.accountLabel,
                        provider: state.provider,
                        plan: state.plan,
                        status: .ok,
                        errorMessage: nil,
                        windows: [
                            QuotaWindow(
                                windowType: .h5,
                                used: pct,
                                limit: 100,
                                unit: .ratio,
                                resetAt: ISO8601Helper.format(resetDate)
                            )
                        ],
                        costUsdToday: state.costUsdToday,
                        fetchedAt: ISO8601Helper.formatFractional(fetchDate),
                        source: .mock
                    ))
                }

                let d7Values = past7dPresets[idx % past7dPresets.count]
                for (offsetIdx, pct) in d7Values.enumerated() {
                    let cyclesBack = d7Values.count - offsetIdx
                    let resetDate = state.reset7d.addingTimeInterval(-Double(cyclesBack) * WindowType.d7.durationSeconds)
                    let fetchDate = resetDate.addingTimeInterval(-600)
                    seedReports.append(QuotaReport(
                        machineId: machineId,
                        accountId: state.accountId,
                        accountLabel: state.accountLabel,
                        provider: state.provider,
                        plan: state.plan,
                        status: .ok,
                        errorMessage: nil,
                        windows: [
                            QuotaWindow(
                                windowType: .d7,
                                used: pct,
                                limit: 100,
                                unit: .ratio,
                                resetAt: ISO8601Helper.format(resetDate)
                            )
                        ],
                        costUsdToday: state.costUsdToday,
                        fetchedAt: ISO8601Helper.formatFractional(fetchDate),
                        source: .mock
                    ))
                }
            }

            return seedReports
        }
    }

    private func ensureInitialized(now: Date) {
        guard !initialized else { return }
        initialized = true

        states = [
            AccountState(
                accountId: "claude-pro-main",
                accountLabel: "Claude Code",
                provider: .claude,
                plan: "Pro",
                used5h: 78,
                reset5h: now.addingTimeInterval(1 * 3600 + 12 * 60),
                used7d: 62,
                reset7d: now.addingTimeInterval(2 * 86400 + 4 * 3600),
                costUsdToday: 6.42
            ),
            AccountState(
                accountId: "codex-plus-main",
                accountLabel: "Codex",
                provider: .codex,
                plan: "Plus",
                used5h: 24,
                reset5h: now.addingTimeInterval(3 * 3600 + 40 * 60),
                used7d: 31,
                reset7d: now.addingTimeInterval(3 * 86400 + 10 * 3600),
                costUsdToday: 2.15
            ),
            AccountState(
                accountId: "agy-pro-main",
                accountLabel: "Antigravity (agy)",
                provider: .agy,
                plan: "Pro",
                used5h: 18,
                reset5h: now.addingTimeInterval(4 * 3600 + 5 * 60),
                used7d: 22,
                reset7d: now.addingTimeInterval(1 * 86400 + 14 * 3600),
                costUsdToday: 1.38
            )
        ]
    }
}
