import Foundation

public enum Provider: String, Codable, Sendable, CaseIterable {
    case claude
    case codex
    case agy

    public var sortOrder: Int {
        switch self {
        case .claude: return 0
        case .codex: return 1
        case .agy: return 2
        }
    }

    public var defaultShortName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .agy: return "agy"
        }
    }
}

public enum QuotaStatus: String, Codable, Sendable, CaseIterable {
    case ok
    case stale
    case authExpired = "auth_expired"
    case error
}

public enum WindowType: String, Codable, Sendable, CaseIterable {
    case h5 = "5h"
    case d7 = "7d"
    case daily
    case monthly

    public var durationSeconds: TimeInterval {
        switch self {
        case .h5: return 5 * 3600
        case .d7: return 7 * 86400
        case .daily: return 86400
        case .monthly: return 30 * 86400
        }
    }

    public var displayTitle: String {
        switch self {
        case .h5: return "5h 窗口"
        case .d7: return "7d 周额度"
        case .daily: return "今日额度"
        case .monthly: return "月度额度"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .h5: return 0
        case .d7: return 1
        case .daily: return 2
        case .monthly: return 3
        }
    }
}

public enum QuotaUnit: String, Codable, Sendable, CaseIterable {
    case ratio
    case tokens
    case requests
    case usd
}

public enum QuotaSource: String, Codable, Sendable, CaseIterable {
    case localTokenApi = "local_token_api"
    case cliStatus = "cli_status"
    case logEstimate = "log_estimate"
    case adminApi = "admin_api"
    case mock
}

public struct QuotaWindow: Codable, Sendable, Equatable {
    public let windowType: WindowType
    public let used: Double
    public let limit: Double
    public let unit: QuotaUnit
    public let resetAt: String

    enum CodingKeys: String, CodingKey {
        case windowType = "window_type"
        case used
        case limit
        case unit
        case resetAt = "reset_at"
    }

    public init(
        windowType: WindowType,
        used: Double,
        limit: Double,
        unit: QuotaUnit,
        resetAt: String
    ) {
        self.windowType = windowType
        self.used = used
        self.limit = limit
        self.unit = unit
        self.resetAt = resetAt
    }

    public var usagePercent: Double {
        guard limit > 0 else { return 0 }
        if limit == 100 {
            return min(100, max(0, used))
        }
        return min(100, max(0, (used / limit) * 100.0))
    }

    public var resetDate: Date? {
        ISO8601Helper.parse(resetAt)
    }
}

/// Unified quota snapshot emitted by every Collector Adapter.
/// Zero-credential rule: API keys, OAuth tokens, cookies, and Keychain data
/// must never appear in this payload.
public struct QuotaReport: Codable, Sendable, Equatable {
    public let machineId: String
    public let accountId: String
    public let accountLabel: String
    public let provider: Provider
    public let plan: String
    public let status: QuotaStatus
    public let errorMessage: String?
    public let windows: [QuotaWindow]
    public let costUsdToday: Double
    public let fetchedAt: String
    public let source: QuotaSource

    enum CodingKeys: String, CodingKey {
        case machineId = "machine_id"
        case accountId = "account_id"
        case accountLabel = "account_label"
        case provider
        case plan
        case status
        case errorMessage = "error_message"
        case windows
        case costUsdToday = "cost_usd_today"
        case fetchedAt = "fetched_at"
        case source
    }

    public init(
        machineId: String,
        accountId: String,
        accountLabel: String,
        provider: Provider,
        plan: String,
        status: QuotaStatus,
        errorMessage: String? = nil,
        windows: [QuotaWindow],
        costUsdToday: Double,
        fetchedAt: String,
        source: QuotaSource
    ) {
        self.machineId = machineId
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.provider = provider
        self.plan = plan
        self.status = status
        self.errorMessage = errorMessage
        self.windows = windows
        self.costUsdToday = costUsdToday
        self.fetchedAt = fetchedAt
        self.source = source
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(machineId, forKey: .machineId)
        try container.encode(accountId, forKey: .accountId)
        try container.encode(accountLabel, forKey: .accountLabel)
        try container.encode(provider, forKey: .provider)
        try container.encode(plan, forKey: .plan)
        try container.encode(status, forKey: .status)
        // Explicitly emit `"error_message": null` when nil to match the schema contract.
        try container.encode(errorMessage, forKey: .errorMessage)
        try container.encode(windows, forKey: .windows)
        try container.encode(costUsdToday, forKey: .costUsdToday)
        try container.encode(fetchedAt, forKey: .fetchedAt)
        try container.encode(source, forKey: .source)
    }

    public var fetchedDate: Date? {
        ISO8601Helper.parse(fetchedAt)
    }

    /// Decodes a single `QuotaReport`, `[QuotaReport]`, or `{"reports": [QuotaReport]}`.
    public static func decodeFlexiblePayload(from data: Data) throws -> [QuotaReport] {
        let decoder = JSONDecoder()
        if let array = try? decoder.decode([QuotaReport].self, from: data) {
            return array
        }
        if let single = try? decoder.decode(QuotaReport.self, from: data) {
            return [single]
        }
        struct WrappedReports: Decodable {
            let reports: [QuotaReport]
        }
        let wrapped = try decoder.decode(WrappedReports.self, from: data)
        return wrapped.reports
    }
}
