import Foundation

/// Real quota collector for **Claude Code / Anthropic** (`source: .localTokenApi`,
/// with `~/.claude/usage-cache.json` local fallback).
///
/// Zero-credential principle: OAuth tokens and Keychain credentials are read strictly
/// in-memory on this machine and are never emitted in `QuotaReport` or logs.
public final class ClaudeAdapter: QuotaAdapter, @unchecked Sendable {
    public let adapterName = "claude"
    public let defaultProvider: Provider? = .claude

    private struct LocalCredentials {
        let accessToken: String
        let subscriptionType: String?
    }

    private struct CredentialsFile: Decodable {
        struct OAuthPayload: Decodable {
            let accessToken: String?
            let subscriptionType: String?
        }
        let claudeAiOauth: OAuthPayload?
    }

    private struct ClaudeConfigFile: Decodable {
        struct OAuthAccount: Decodable {
            let accountUuid: String?
        }
        let oauthAccount: OAuthAccount?
    }

    private struct AnthropicUsageAPIResponse: Decodable {
        struct WindowBlock: Decodable {
            let utilization: Double?
            let utilizationPrecise: Double?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case utilization
                case utilizationPrecise = "utilization_precise"
                case resetsAt = "resets_at"
            }
        }

        let fiveHour: WindowBlock?
        let sevenDay: WindowBlock?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    private struct UsageCacheFile: Decodable {
        struct RateLimits: Decodable {
            struct Bucket: Decodable {
                let usedPercentage: Double?
                let resetsAt: Double?

                enum CodingKeys: String, CodingKey {
                    case usedPercentage = "used_percentage"
                    case resetsAt = "resets_at"
                }
            }
            let fiveHour: Bucket?
            let sevenDay: Bucket?

            enum CodingKeys: String, CodingKey {
                case fiveHour = "five_hour"
                case sevenDay = "seven_day"
            }
        }
        let rateLimits: RateLimits?

        enum CodingKeys: String, CodingKey {
            case rateLimits = "rate_limits"
        }
    }

    private let lock = NSLock()
    private var keychainDenied = false
    private var cachedCredentials: LocalCredentials?
    private var lastSuccessReport: QuotaReport?
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: cfg)
    }

    public func collect(machineId: String, now: Date) async throws -> [QuotaReport] {
        let spend = LocalSpendScanner.shared.collectClaudeSpend(now: now)
        let report = await collectQuotaOnly(machineId: machineId, now: now)
        return [
            QuotaReport(
                machineId: report.machineId,
                accountId: report.accountId,
                accountLabel: report.accountLabel,
                provider: report.provider,
                plan: report.plan,
                status: report.status,
                errorMessage: report.errorMessage,
                windows: report.windows,
                costUsdToday: spend.todayCostUsd,
                fetchedAt: report.fetchedAt,
                source: report.source,
                hourlySpend: spend.buckets
            )
        ]
    }

    private func collectQuotaOnly(machineId: String, now: Date) async -> QuotaReport {
        let hadCachedBefore = lock.withLock { cachedCredentials != nil }
        let credentials = await loadLocalCredentials(forceReload: false)
        let plan = AdapterUtilities.capitalizePlan(credentials?.subscriptionType ?? "Pro")
        let accountId = deriveAccountId(plan: plan)

        guard let creds = credentials, !creds.accessToken.isEmpty else {
            if let cacheReport = loadUsageCacheFallback(machineId: machineId, accountId: accountId, plan: plan, now: now) {
                return cacheReport
            }
            return QuotaReport(
                machineId: machineId,
                accountId: accountId,
                accountLabel: "Claude Code",
                provider: .claude,
                plan: plan,
                status: .authExpired,
                errorMessage: "未检测到 Claude Code 登录凭证（请先在终端运行 claude 登录）",
                windows: [],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            )
        }

        do {
            let report = try await fetchLiveUsage(
                accessToken: creds.accessToken,
                machineId: machineId,
                accountId: accountId,
                plan: plan,
                now: now
            )
            lock.withLock {
                lastSuccessReport = report
            }
            return report
        } catch let apiError as ClaudeAPIError {
            switch apiError {
            case .unauthorized:
                // If token came from in-memory cache, reload once in case Claude CLI refreshed it.
                if hadCachedBefore {
                    lock.withLock { cachedCredentials = nil }
                    if let refreshed = await loadLocalCredentials(forceReload: true),
                       refreshed.accessToken != creds.accessToken {
                        do {
                            let refreshedPlan = AdapterUtilities.capitalizePlan(refreshed.subscriptionType ?? plan)
                            let retried = try await fetchLiveUsage(
                                accessToken: refreshed.accessToken,
                                machineId: machineId,
                                accountId: accountId,
                                plan: refreshedPlan,
                                now: now
                            )
                            lock.withLock { lastSuccessReport = retried }
                            return retried
                        } catch {
                            // Fall through to authExpired below
                        }
                    }
                } else {
                    lock.withLock { cachedCredentials = nil }
                }

                return QuotaReport(
                    machineId: machineId,
                    accountId: accountId,
                    accountLabel: "Claude Code",
                    provider: .claude,
                    plan: plan,
                    status: .authExpired,
                    errorMessage: "Claude OAuth 登录态已过期，请在终端重新登录 claude",
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .localTokenApi
                )
            case .rateLimited, .httpError, .invalidPayload:
                return fallbackReport(
                    machineId: machineId,
                    accountId: accountId,
                    plan: plan,
                    now: now,
                    reason: apiError.localizedDescription
                )
            }
        } catch {
            return fallbackReport(
                machineId: machineId,
                accountId: accountId,
                plan: plan,
                now: now,
                reason: "Anthropic 接口网络异常: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Live API & Parser

    private enum ClaudeAPIError: Error, LocalizedError {
        case unauthorized
        case rateLimited
        case httpError(Int)
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .unauthorized:
                return "Claude OAuth 登录态已过期"
            case .rateLimited:
                return "Anthropic 接口限流，显示最近缓存"
            case .httpError(let code):
                return "Anthropic 接口返回 HTTP \(code)"
            case .invalidPayload:
                return "Anthropic 接口返回结构异常"
            }
        }
    }

    private func fetchLiveUsage(
        accessToken: String,
        machineId: String,
        accountId: String,
        plan: String,
        now: Date
    ) async throws -> QuotaReport {
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            throw ClaudeAPIError.invalidPayload
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AgentCalendar/0.1", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClaudeAPIError.invalidPayload
        }

        switch http.statusCode {
        case 200...299:
            do {
                return try Self.parseUsageResponse(
                    data,
                    machineId: machineId,
                    accountId: accountId,
                    plan: plan,
                    now: now
                )
            } catch {
                throw ClaudeAPIError.invalidPayload
            }
        case 401, 403:
            throw ClaudeAPIError.unauthorized
        case 429:
            throw ClaudeAPIError.rateLimited
        default:
            throw ClaudeAPIError.httpError(http.statusCode)
        }
    }

    public static func parseUsageResponse(
        _ data: Data,
        machineId: String,
        accountId: String,
        plan: String,
        now: Date
    ) throws -> QuotaReport {
        let decoded = try JSONDecoder().decode(AnthropicUsageAPIResponse.self, from: data)
        var windows: [QuotaWindow] = []

        if let h5 = decoded.fiveHour {
            let pct = clampAndRoundPercent(h5.utilizationPrecise ?? h5.utilization ?? 0)
            let resetStr = normalizeISO8601(h5.resetsAt)
            windows.append(QuotaWindow(
                windowType: .h5,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        if let d7 = decoded.sevenDay {
            let pct = clampAndRoundPercent(d7.utilizationPrecise ?? d7.utilization ?? 0)
            let resetStr = normalizeISO8601(d7.resetsAt)
            windows.append(QuotaWindow(
                windowType: .d7,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Claude Code",
            provider: .claude,
            plan: plan,
            status: .ok,
            errorMessage: nil,
            windows: windows,
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )
    }

    // MARK: - Local Credential Discovery & Cache Fallbacks

    private func loadLocalCredentials(forceReload: Bool = false) async -> LocalCredentials? {
        if !forceReload, let cached = lock.withLock({ cachedCredentials }) {
            return cached
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let credsPath = "\(home)/.claude/.credentials.json"

        if FileManager.default.fileExists(atPath: credsPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: credsPath)),
           let parsed = parseCredentialsJSON(data) {
            lock.withLock { cachedCredentials = parsed }
            return parsed
        }

        let denied = lock.withLock { keychainDenied }
        if denied {
            return nil
        }

        // Read via Apple-signed `/usr/bin/security` instead of direct `SecItemCopyMatching`
        // to match Claude Code's `apple-tool:` partition ACL and avoid macOS double prompts.
        if let cliOutput = try? await AdapterUtilities.runProcess(
            executablePath: "/usr/bin/security",
            arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
            timeoutSeconds: 4
        ) {
            if cliOutput.exitCode == 0 {
                let trimmed = cliOutput.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = trimmed.data(using: .utf8),
                   let parsed = parseCredentialsJSON(data) {
                    lock.withLock { cachedCredentials = parsed }
                    return parsed
                }
            } else if cliOutput.exitCode != 44 {
                // Exit code 44 is errSecItemNotFound; any other failure (e.g. denied/interaction not allowed)
                // stops further Keychain queries in this session.
                lock.withLock { keychainDenied = true }
            }
        }

        return nil
    }

    private func parseCredentialsJSON(_ data: Data) -> LocalCredentials? {
        guard let decoded = try? JSONDecoder().decode(CredentialsFile.self, from: data),
              let token = decoded.claudeAiOauth?.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        return LocalCredentials(
            accessToken: token,
            subscriptionType: decoded.claudeAiOauth?.subscriptionType
        )
    }

    private func deriveAccountId(plan: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let claudeJSONPath = "\(home)/.claude.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: claudeJSONPath)),
           let decoded = try? JSONDecoder().decode(ClaudeConfigFile.self, from: data),
           let uuid = decoded.oauthAccount?.accountUuid?.trimmingCharacters(in: .whitespacesAndNewlines),
           !uuid.isEmpty {
            return "claude-\(AdapterUtilities.shortHash(uuid))"
        }
        return "claude-\(plan.lowercased())-main"
    }

    private func fallbackReport(
        machineId: String,
        accountId: String,
        plan: String,
        now: Date,
        reason: String
    ) -> QuotaReport {
        if let cached = lock.withLock({ lastSuccessReport }) {
            return QuotaReport(
                machineId: machineId,
                accountId: cached.accountId,
                accountLabel: cached.accountLabel,
                provider: .claude,
                plan: cached.plan,
                status: .stale,
                errorMessage: reason,
                windows: cached.windows,
                costUsdToday: cached.costUsdToday,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: cached.source
            )
        }

        if let cacheReport = loadUsageCacheFallback(machineId: machineId, accountId: accountId, plan: plan, now: now, note: reason) {
            return cacheReport
        }

        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Claude Code",
            provider: .claude,
            plan: plan,
            status: .error,
            errorMessage: reason,
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )
    }

    private func loadUsageCacheFallback(
        machineId: String,
        accountId: String,
        plan: String,
        now: Date,
        note: String? = nil
    ) -> QuotaReport? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cachePath = "\(home)/.claude/usage-cache.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath)) else {
            return nil
        }
        return Self.parseUsageCache(data, machineId: machineId, accountId: accountId, plan: plan, now: now, note: note)
    }

    public static func parseUsageCache(
        _ data: Data,
        machineId: String,
        accountId: String,
        plan: String,
        now: Date,
        note: String? = nil
    ) -> QuotaReport? {
        guard let decoded = try? JSONDecoder().decode(UsageCacheFile.self, from: data),
              let limits = decoded.rateLimits else {
            return nil
        }

        var windows: [QuotaWindow] = []
        if let h5 = limits.fiveHour, let pct = h5.usedPercentage {
            let resetStr = h5.resetsAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: .h5,
                used: clampAndRoundPercent(pct),
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }
        if let d7 = limits.sevenDay, let pct = d7.usedPercentage {
            let resetStr = d7.resetsAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: .d7,
                used: clampAndRoundPercent(pct),
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        guard !windows.isEmpty else { return nil }
        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Claude Code",
            provider: .claude,
            plan: plan,
            status: .stale,
            errorMessage: note ?? "已回退读取 ~/.claude/usage-cache.json 本地缓存",
            windows: windows,
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .logEstimate
        )
    }

    private static func clampAndRoundPercent(_ raw: Double) -> Double {
        let clamped = min(100, max(0, raw))
        return (clamped * 10).rounded() / 10
    }

    private static func normalizeISO8601(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let parsed = ISO8601Helper.parse(raw) else {
            return ""
        }
        return ISO8601Helper.format(parsed)
    }
}
