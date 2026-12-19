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
                var addedUsd: Double = 0
                if delta5h > 0 {
                    states[idx].used7d = min(98, max(5, states[idx].used7d + 0.5))
                    addedUsd = Double.random(in: 0.04...0.28)
                    states[idx].costUsdToday += addedUsd
                }

                let state = states[idx]
                let curHourTs = Int64(floor(now.timeIntervalSince1970 / 3600.0) * 3600.0)
                let baseHourly = Self.syntheticHourlyCost(provider: state.provider, hourTs: curHourTs)
                let currentHourBucket = HourlySpendBucket(
                    hourTs: curHourTs,
                    costUsd: (baseHourly.cost + addedUsd),
                    inputTokens: baseHourly.input,
                    outputTokens: baseHourly.output,
                    cacheReadTokens: baseHourly.cacheRead,
                    cacheWriteTokens: 0
                )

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
                    source: .mock,
                    hourlySpend: [currentHourBucket]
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

                // Seed progressive intra-cycle samples for the current 5h and 7d cycles
                // so hover breakdown charts immediately display hourly and daily consumption.
                let calendar = Calendar.current
                let current5hStart = state.reset5h.addingTimeInterval(-WindowType.h5.durationSeconds)
                let h5Weights: [Double] = [0.16, 0.28, 0.34, 0.22]
                var cumulative5h: Double = 0
                var hourCursor = calendar.dateInterval(of: .hour, for: current5hStart)?.start ?? current5hStart
                var h5StepIdx = 0
                while hourCursor <= now && h5StepIdx < 5 {
                    let nextHour = calendar.date(byAdding: .hour, value: 1, to: hourCursor) ?? hourCursor.addingTimeInterval(3600)
                    let isLastSlot = nextHour > now
                    let slotSample = isLastSlot
                        ? now.addingTimeInterval(-30)
                        : max(current5hStart.addingTimeInterval(60), min(now.addingTimeInterval(-60), hourCursor.addingTimeInterval(1800)))
                    if slotSample < now {
                        let weight = h5StepIdx < h5Weights.count ? h5Weights[h5StepIdx] : 0.1
                        cumulative5h = min(state.used5h, cumulative5h + state.used5h * weight)
                        let val = isLastSlot ? state.used5h : (cumulative5h * 10).rounded() / 10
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
                                    used: val,
                                    limit: 100,
                                    unit: .ratio,
                                    resetAt: ISO8601Helper.format(state.reset5h)
                                )
                            ],
                            costUsdToday: state.costUsdToday,
                            fetchedAt: ISO8601Helper.formatFractional(slotSample),
                            source: .mock
                        ))
                    }
                    hourCursor = nextHour
                    h5StepIdx += 1
                }

                let current7dStart = state.reset7d.addingTimeInterval(-WindowType.d7.durationSeconds)
                let d7Weights: [Double] = [0.14, 0.22, 0.19, 0.12, 0.18, 0.15]
                var cumulative7d: Double = 0
                var dayCursor = calendar.startOfDay(for: current7dStart)
                var d7StepIdx = 0
                while dayCursor <= now && d7StepIdx < 7 {
                    let nextDay = calendar.date(byAdding: .day, value: 1, to: dayCursor) ?? dayCursor.addingTimeInterval(86400)
                    let isLastDay = nextDay > now
                    let sampleTime = isLastDay
                        ? now.addingTimeInterval(-15)
                        : min(now.addingTimeInterval(-60), max(current7dStart.addingTimeInterval(120), dayCursor.addingTimeInterval(12 * 3600)))
                    if sampleTime < now {
                        let weight = d7StepIdx < d7Weights.count ? d7Weights[d7StepIdx] : 0.12
                        cumulative7d = min(state.used7d, cumulative7d + state.used7d * weight)
                        let val = isLastDay ? state.used7d : (cumulative7d * 10).rounded() / 10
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
                                    used: val,
                                    limit: 100,
                                    unit: .ratio,
                                    resetAt: ISO8601Helper.format(state.reset7d)
                                )
                            ],
                            costUsdToday: state.costUsdToday,
                            fetchedAt: ISO8601Helper.formatFractional(sampleTime),
                            source: .mock
                        ))
                    }
                    dayCursor = nextDay
                    d7StepIdx += 1
                }

                // Seed 30-day synthetic hourly spend buckets + combined latest snapshot at `now`.
                let currentHourTs = Int64(floor(now.timeIntervalSince1970 / 3600.0) * 3600.0)
                var spendBuckets: [HourlySpendBucket] = []
                for hoursBack in stride(from: 30 * 24, through: 0, by: -1) {
                    let hTs = currentHourTs - Int64(hoursBack * 3600)
                    let synthetic = Self.syntheticHourlyCost(provider: state.provider, hourTs: hTs)
                    if synthetic.cost > 0 {
                        spendBuckets.append(HourlySpendBucket(
                            hourTs: hTs,
                            costUsd: synthetic.cost,
                            inputTokens: synthetic.input,
                            outputTokens: synthetic.output,
                            cacheReadTokens: synthetic.cacheRead,
                            cacheWriteTokens: 0
                        ))
                    }
                }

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
                            used: state.used5h,
                            limit: 100,
                            unit: .ratio,
                            resetAt: ISO8601Helper.format(state.reset5h)
                        ),
                        QuotaWindow(
                            windowType: .d7,
                            used: state.used7d,
                            limit: 100,
                            unit: .ratio,
                            resetAt: ISO8601Helper.format(state.reset7d)
                        )
                    ],
                    costUsdToday: state.costUsdToday,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .mock,
                    hourlySpend: spendBuckets
                ))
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

    private static func syntheticHourlyCost(provider: Provider, hourTs: Int64) -> (cost: Double, input: Int64, output: Int64, cacheRead: Int64) {
        let hourDate = Date(timeIntervalSince1970: TimeInterval(hourTs))
        let hourOfDay = Calendar.current.component(.hour, from: hourDate)
        // Quiet overnight hours (0..7)
        if hourOfDay >= 0 && hourOfDay <= 7 {
            return (0, 0, 0, 0)
        }
        let seed = abs((hourTs / 3600) &* 2654435761) % 100
        if seed < 30 {
            return (0, 0, 0, 0)
        }
        let factor = 0.4 + Double(seed) / 100.0
        let baseCost: Double
        switch provider {
        case .claude: baseCost = 0.48 * factor
        case .codex: baseCost = 0.24 * factor
        case .agy: baseCost = 0.16 * factor
        }
        let input = Int64(baseCost * 12_000)
        let output = Int64(baseCost * 3_500)
        let cacheRead = Int64(baseCost * 110_000)
        return ((baseCost * 1000).rounded() / 1000, input, output, cacheRead)
    }
}
