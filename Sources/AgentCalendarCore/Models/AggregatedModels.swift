import Foundation

public enum BadgeTone: String, Codable, Sendable, Equatable {
    case amber
    case emerald
    case sky
    case red
    case zinc
}

public struct MachineRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { machineId }
    public let machineId: String
    public let firstSeenAt: String
    public let lastSeenAt: String
    public let isOffline: Bool

    enum CodingKeys: String, CodingKey {
        case machineId = "machine_id"
        case firstSeenAt = "first_seen_at"
        case lastSeenAt = "last_seen_at"
        case isOffline = "is_offline"
    }

    public init(machineId: String, firstSeenAt: String, lastSeenAt: String, isOffline: Bool) {
        self.machineId = machineId
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.isOffline = isOffline
    }
}

public struct UsageBreakdownSlice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let startAt: String
    public let endAt: String
    public let label: String
    public let consumedPercent: Double
    public let endUsedPercent: Double?
    public let isCurrent: Bool
    public let isFuture: Bool
    public let hasData: Bool
    public let costUsd: Double
    public let totalTokens: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case startAt = "start_at"
        case endAt = "end_at"
        case label
        case consumedPercent = "consumed_percent"
        case endUsedPercent = "end_used_percent"
        case isCurrent = "is_current"
        case isFuture = "is_future"
        case hasData = "has_data"
        case costUsd = "cost_usd"
        case totalTokens = "total_tokens"
    }

    public init(
        id: String,
        startAt: String,
        endAt: String,
        label: String,
        consumedPercent: Double,
        endUsedPercent: Double?,
        isCurrent: Bool,
        isFuture: Bool,
        hasData: Bool,
        costUsd: Double = 0,
        totalTokens: Int64 = 0
    ) {
        self.id = id
        self.startAt = startAt
        self.endAt = endAt
        self.label = label
        self.consumedPercent = min(100, max(0, (consumedPercent * 10).rounded() / 10))
        self.endUsedPercent = endUsedPercent
        self.isCurrent = isCurrent
        self.isFuture = isFuture
        self.hasData = hasData
        self.costUsd = max(0, costUsd)
        self.totalTokens = max(0, totalTokens)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.startAt = try container.decode(String.self, forKey: .startAt)
        self.endAt = try container.decode(String.self, forKey: .endAt)
        self.label = try container.decode(String.self, forKey: .label)
        self.consumedPercent = try container.decode(Double.self, forKey: .consumedPercent)
        self.endUsedPercent = try container.decodeIfPresent(Double.self, forKey: .endUsedPercent)
        self.isCurrent = try container.decode(Bool.self, forKey: .isCurrent)
        self.isFuture = try container.decode(Bool.self, forKey: .isFuture)
        self.hasData = try container.decode(Bool.self, forKey: .hasData)
        self.costUsd = try container.decodeIfPresent(Double.self, forKey: .costUsd) ?? 0
        self.totalTokens = try container.decodeIfPresent(Int64.self, forKey: .totalTokens) ?? 0
    }
}

public struct AggregatedWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: String { windowType.rawValue }
    public let windowType: WindowType
    public let used: Double
    public let limit: Double
    public let unit: QuotaUnit
    public let usedPercent: Double
    public let pacePercent: Double
    public let densityPercent: Double
    public let rateRatio: Double
    public let resetAt: String
    public let breakdown: [UsageBreakdownSlice]
    public let untrackedBaselinePercent: Double
    public let costUsd: Double
    public let totalTokens: Int64

    enum CodingKeys: String, CodingKey {
        case windowType = "window_type"
        case used
        case limit
        case unit
        case usedPercent = "used_percent"
        case pacePercent = "pace_percent"
        case densityPercent = "density_percent"
        case rateRatio = "rate_ratio"
        case resetAt = "reset_at"
        case breakdown
        case untrackedBaselinePercent = "untracked_baseline_percent"
        case costUsd = "cost_usd"
        case totalTokens = "total_tokens"
    }

    public init(
        windowType: WindowType,
        used: Double,
        limit: Double,
        unit: QuotaUnit,
        usedPercent: Double,
        pacePercent: Double,
        densityPercent: Double,
        rateRatio: Double,
        resetAt: String,
        breakdown: [UsageBreakdownSlice] = [],
        untrackedBaselinePercent: Double = 0,
        costUsd: Double = 0,
        totalTokens: Int64 = 0
    ) {
        self.windowType = windowType
        self.used = used
        self.limit = limit
        self.unit = unit
        self.usedPercent = usedPercent
        self.pacePercent = pacePercent
        self.densityPercent = densityPercent
        self.rateRatio = rateRatio
        self.resetAt = resetAt
        self.breakdown = breakdown
        self.untrackedBaselinePercent = untrackedBaselinePercent
        self.costUsd = max(0, costUsd)
        self.totalTokens = max(0, totalTokens)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.windowType = try container.decode(WindowType.self, forKey: .windowType)
        self.used = try container.decode(Double.self, forKey: .used)
        self.limit = try container.decode(Double.self, forKey: .limit)
        self.unit = try container.decode(QuotaUnit.self, forKey: .unit)
        self.usedPercent = try container.decode(Double.self, forKey: .usedPercent)
        self.pacePercent = try container.decode(Double.self, forKey: .pacePercent)
        self.densityPercent = try container.decode(Double.self, forKey: .densityPercent)
        self.rateRatio = try container.decode(Double.self, forKey: .rateRatio)
        self.resetAt = try container.decode(String.self, forKey: .resetAt)
        self.breakdown = try container.decodeIfPresent([UsageBreakdownSlice].self, forKey: .breakdown) ?? []
        self.untrackedBaselinePercent = try container.decodeIfPresent(Double.self, forKey: .untrackedBaselinePercent) ?? 0
        self.costUsd = try container.decodeIfPresent(Double.self, forKey: .costUsd) ?? 0
        self.totalTokens = try container.decodeIfPresent(Int64.self, forKey: .totalTokens) ?? 0
    }

    public var resetDate: Date? {
        ISO8601Helper.parse(resetAt)
    }
}

public struct TimelineCycle: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let startAt: String
    public let endAt: String
    public let usedPercent: Double
    public let densityPercent: Double
    public let rateRatio: Double
    public let isCurrent: Bool
    public let breakdown: [UsageBreakdownSlice]
    public let untrackedBaselinePercent: Double
    public let costUsd: Double
    public let totalTokens: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case startAt = "start_at"
        case endAt = "end_at"
        case usedPercent = "used_percent"
        case densityPercent = "density_percent"
        case rateRatio = "rate_ratio"
        case isCurrent = "is_current"
        case breakdown
        case untrackedBaselinePercent = "untracked_baseline_percent"
        case costUsd = "cost_usd"
        case totalTokens = "total_tokens"
    }

    public init(
        id: String,
        startAt: String,
        endAt: String,
        usedPercent: Double,
        densityPercent: Double,
        rateRatio: Double,
        isCurrent: Bool,
        breakdown: [UsageBreakdownSlice] = [],
        untrackedBaselinePercent: Double = 0,
        costUsd: Double = 0,
        totalTokens: Int64 = 0
    ) {
        self.id = id
        self.startAt = startAt
        self.endAt = endAt
        self.usedPercent = usedPercent
        self.densityPercent = densityPercent
        self.rateRatio = rateRatio
        self.isCurrent = isCurrent
        self.breakdown = breakdown
        self.untrackedBaselinePercent = untrackedBaselinePercent
        self.costUsd = max(0, costUsd)
        self.totalTokens = max(0, totalTokens)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.startAt = try container.decode(String.self, forKey: .startAt)
        self.endAt = try container.decode(String.self, forKey: .endAt)
        self.usedPercent = try container.decode(Double.self, forKey: .usedPercent)
        self.densityPercent = try container.decode(Double.self, forKey: .densityPercent)
        self.rateRatio = try container.decode(Double.self, forKey: .rateRatio)
        self.isCurrent = try container.decode(Bool.self, forKey: .isCurrent)
        self.breakdown = try container.decodeIfPresent([UsageBreakdownSlice].self, forKey: .breakdown) ?? []
        self.untrackedBaselinePercent = try container.decodeIfPresent(Double.self, forKey: .untrackedBaselinePercent) ?? 0
        self.costUsd = try container.decodeIfPresent(Double.self, forKey: .costUsd) ?? 0
        self.totalTokens = try container.decodeIfPresent(Int64.self, forKey: .totalTokens) ?? 0
    }

    public var startDate: Date? { ISO8601Helper.parse(startAt) }
    public var endDate: Date? { ISO8601Helper.parse(endAt) }
}

public struct AggregatedAccountCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let accountId: String
    public let accountLabel: String
    public let shortLabel: String
    public let provider: Provider
    public let plan: String
    public let status: QuotaStatus
    public let errorMessage: String?
    public let isOffline: Bool
    public let source: QuotaSource
    public let costUsdToday: Double
    public let costUsd30d: Double
    public let totalTokens30d: Int64
    public let fetchedAt: String
    public let primaryMachineId: String
    public let reportingMachines: [String]
    public let onlineMachines: [String]
    public let windows: [AggregatedWindow]
    public let cycles5h: [TimelineCycle]
    public let cycles7d: [TimelineCycle]
    public let badgeText: String
    public let badgeTone: BadgeTone

    enum CodingKeys: String, CodingKey {
        case id
        case accountId = "account_id"
        case accountLabel = "account_label"
        case shortLabel = "short_label"
        case provider
        case plan
        case status
        case errorMessage = "error_message"
        case isOffline = "is_offline"
        case source
        case costUsdToday = "cost_usd_today"
        case costUsd30d = "cost_usd_30d"
        case totalTokens30d = "total_tokens_30d"
        case fetchedAt = "fetched_at"
        case primaryMachineId = "primary_machine_id"
        case reportingMachines = "reporting_machines"
        case onlineMachines = "online_machines"
        case windows
        case cycles5h = "cycles_5h"
        case cycles7d = "cycles_7d"
        case badgeText = "badge_text"
        case badgeTone = "badge_tone"
    }

    public init(
        id: String,
        accountId: String,
        accountLabel: String,
        shortLabel: String,
        provider: Provider,
        plan: String,
        status: QuotaStatus,
        errorMessage: String?,
        isOffline: Bool,
        source: QuotaSource,
        costUsdToday: Double,
        costUsd30d: Double = 0,
        totalTokens30d: Int64 = 0,
        fetchedAt: String,
        primaryMachineId: String,
        reportingMachines: [String],
        onlineMachines: [String],
        windows: [AggregatedWindow],
        cycles5h: [TimelineCycle],
        cycles7d: [TimelineCycle],
        badgeText: String,
        badgeTone: BadgeTone
    ) {
        self.id = id
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.shortLabel = shortLabel
        self.provider = provider
        self.plan = plan
        self.status = status
        self.errorMessage = errorMessage
        self.isOffline = isOffline
        self.source = source
        self.costUsdToday = costUsdToday
        self.costUsd30d = max(0, costUsd30d)
        self.totalTokens30d = max(0, totalTokens30d)
        self.fetchedAt = fetchedAt
        self.primaryMachineId = primaryMachineId
        self.reportingMachines = reportingMachines
        self.onlineMachines = onlineMachines
        self.windows = windows
        self.cycles5h = cycles5h
        self.cycles7d = cycles7d
        self.badgeText = badgeText
        self.badgeTone = badgeTone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.accountId = try container.decode(String.self, forKey: .accountId)
        self.accountLabel = try container.decode(String.self, forKey: .accountLabel)
        self.shortLabel = try container.decode(String.self, forKey: .shortLabel)
        self.provider = try container.decode(Provider.self, forKey: .provider)
        self.plan = try container.decode(String.self, forKey: .plan)
        self.status = try container.decode(QuotaStatus.self, forKey: .status)
        self.errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self.isOffline = try container.decode(Bool.self, forKey: .isOffline)
        self.source = try container.decode(QuotaSource.self, forKey: .source)
        self.costUsdToday = try container.decode(Double.self, forKey: .costUsdToday)
        self.costUsd30d = try container.decodeIfPresent(Double.self, forKey: .costUsd30d) ?? 0
        self.totalTokens30d = try container.decodeIfPresent(Int64.self, forKey: .totalTokens30d) ?? 0
        self.fetchedAt = try container.decode(String.self, forKey: .fetchedAt)
        self.primaryMachineId = try container.decode(String.self, forKey: .primaryMachineId)
        self.reportingMachines = try container.decode([String].self, forKey: .reportingMachines)
        self.onlineMachines = try container.decode([String].self, forKey: .onlineMachines)
        self.windows = try container.decode([AggregatedWindow].self, forKey: .windows)
        self.cycles5h = try container.decode([TimelineCycle].self, forKey: .cycles5h)
        self.cycles7d = try container.decode([TimelineCycle].self, forKey: .cycles7d)
        self.badgeText = try container.decode(String.self, forKey: .badgeText)
        self.badgeTone = try container.decode(BadgeTone.self, forKey: .badgeTone)
    }

    public var fetchedDate: Date? {
        ISO8601Helper.parse(fetchedAt)
    }

    public func window(_ type: WindowType) -> AggregatedWindow? {
        windows.first { $0.windowType == type }
    }
}

public struct AgentSpend30dItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let accountId: String
    public let accountLabel: String
    public let shortLabel: String
    public let provider: Provider
    public let costUsd: Double
    public let totalTokens: Int64
    public let sharePercent: Double
    public let todayCostUsd: Double

    enum CodingKeys: String, CodingKey {
        case id
        case accountId = "account_id"
        case accountLabel = "account_label"
        case shortLabel = "short_label"
        case provider
        case costUsd = "cost_usd"
        case totalTokens = "total_tokens"
        case sharePercent = "share_percent"
        case todayCostUsd = "today_cost_usd"
    }

    public init(
        id: String,
        accountId: String,
        accountLabel: String,
        shortLabel: String,
        provider: Provider,
        costUsd: Double,
        totalTokens: Int64,
        sharePercent: Double,
        todayCostUsd: Double
    ) {
        self.id = id
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.shortLabel = shortLabel
        self.provider = provider
        self.costUsd = max(0, costUsd)
        self.totalTokens = max(0, totalTokens)
        self.sharePercent = min(100, max(0, sharePercent))
        self.todayCostUsd = max(0, todayCostUsd)
    }
}

public struct SpendSummary30d: Codable, Sendable, Equatable {
    public let totalCostUsd: Double
    public let totalTokens: Int64
    public let todayCostUsd: Double
    public let windowStartAt: String
    public let windowEndAt: String
    public let agents: [AgentSpend30dItem]

    enum CodingKeys: String, CodingKey {
        case totalCostUsd = "total_cost_usd"
        case totalTokens = "total_tokens"
        case todayCostUsd = "today_cost_usd"
        case windowStartAt = "window_start_at"
        case windowEndAt = "window_end_at"
        case agents
    }

    public init(
        totalCostUsd: Double,
        totalTokens: Int64,
        todayCostUsd: Double,
        windowStartAt: String,
        windowEndAt: String,
        agents: [AgentSpend30dItem]
    ) {
        self.totalCostUsd = max(0, totalCostUsd)
        self.totalTokens = max(0, totalTokens)
        self.todayCostUsd = max(0, todayCostUsd)
        self.windowStartAt = windowStartAt
        self.windowEndAt = windowEndAt
        self.agents = agents
    }
}

public struct AggregatedQuotasResponse: Codable, Sendable, Equatable {
    public let serverTime: String
    public let accounts: [AggregatedAccountCard]
    public let machines: [MachineRecord]
    public let recommendedLabels: [String]
    public let spendSummary30d: SpendSummary30d?

    enum CodingKeys: String, CodingKey {
        case serverTime = "server_time"
        case accounts
        case machines
        case recommendedLabels = "recommended_labels"
        case spendSummary30d = "spend_summary_30d"
    }

    public init(
        serverTime: String,
        accounts: [AggregatedAccountCard],
        machines: [MachineRecord],
        recommendedLabels: [String],
        spendSummary30d: SpendSummary30d? = nil
    ) {
        self.serverTime = serverTime
        self.accounts = accounts
        self.machines = machines
        self.recommendedLabels = recommendedLabels
        self.spendSummary30d = spendSummary30d
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.serverTime = try container.decode(String.self, forKey: .serverTime)
        self.accounts = try container.decode([AggregatedAccountCard].self, forKey: .accounts)
        self.machines = try container.decode([MachineRecord].self, forKey: .machines)
        self.recommendedLabels = try container.decode([String].self, forKey: .recommendedLabels)
        self.spendSummary30d = try container.decodeIfPresent(SpendSummary30d.self, forKey: .spendSummary30d)
    }
}
