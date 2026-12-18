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
        resetAt: String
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

    enum CodingKeys: String, CodingKey {
        case id
        case startAt = "start_at"
        case endAt = "end_at"
        case usedPercent = "used_percent"
        case densityPercent = "density_percent"
        case rateRatio = "rate_ratio"
        case isCurrent = "is_current"
    }

    public init(
        id: String,
        startAt: String,
        endAt: String,
        usedPercent: Double,
        densityPercent: Double,
        rateRatio: Double,
        isCurrent: Bool
    ) {
        self.id = id
        self.startAt = startAt
        self.endAt = endAt
        self.usedPercent = usedPercent
        self.densityPercent = densityPercent
        self.rateRatio = rateRatio
        self.isCurrent = isCurrent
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

    public var fetchedDate: Date? {
        ISO8601Helper.parse(fetchedAt)
    }

    public func window(_ type: WindowType) -> AggregatedWindow? {
        windows.first { $0.windowType == type }
    }
}

public struct AggregatedQuotasResponse: Codable, Sendable, Equatable {
    public let serverTime: String
    public let accounts: [AggregatedAccountCard]
    public let machines: [MachineRecord]
    public let recommendedLabels: [String]

    enum CodingKeys: String, CodingKey {
        case serverTime = "server_time"
        case accounts
        case machines
        case recommendedLabels = "recommended_labels"
    }

    public init(
        serverTime: String,
        accounts: [AggregatedAccountCard],
        machines: [MachineRecord],
        recommendedLabels: [String]
    ) {
        self.serverTime = serverTime
        self.accounts = accounts
        self.machines = machines
        self.recommendedLabels = recommendedLabels
    }
}
