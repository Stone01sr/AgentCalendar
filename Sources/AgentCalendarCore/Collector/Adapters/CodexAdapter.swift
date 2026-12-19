import Foundation

/// Real quota collector for **OpenAI Codex** (`source: .localTokenApi` via ChatGPT backend
/// usage API using `~/.codex/auth.json`, with `~/.codex/sessions/**/*.jsonl` fallback).
///
/// Zero-CodexBar & zero-credential transmission: auth tokens stay strictly local inside
/// this adapter and are never emitted in `QuotaReport` payloads or logs.
public final class CodexAdapter: QuotaAdapter, @unchecked Sendable {
    public let adapterName = "codex"
    public let defaultProvider: Provider? = .codex

    private struct CodexAuthFile: Decodable {
        struct Tokens: Decodable {
            let accessToken: String?
            let accountId: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case accountId = "account_id"
            }
        }
        let tokens: Tokens?
    }

    private struct CodexUsageAPIResponse: Decodable {
        struct RateLimitWindow: Decodable {
            let usedPercent: Double?
            let limitWindowSeconds: Int?
            let resetAt: Double?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case limitWindowSeconds = "limit_window_seconds"
                case resetAt = "reset_at"
            }
        }

        struct RateLimitBlock: Decodable {
            let primaryWindow: RateLimitWindow?
            let secondaryWindow: RateLimitWindow?

            enum CodingKeys: String, CodingKey {
                case primaryWindow = "primary_window"
                case secondaryWindow = "secondary_window"
            }
        }

        let planType: String?
        let rateLimit: RateLimitBlock?

        enum CodingKeys: String, CodingKey {
            case planType = "plan_type"
            case rateLimit = "rate_limit"
        }
    }

    private struct SessionEventLine: Decodable {
        struct Payload: Decodable {
            struct RateLimits: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double?
                    let windowMinutes: Int?
                    let resetsAt: Double?

                    enum CodingKeys: String, CodingKey {
                        case usedPercent = "used_percent"
                        case windowMinutes = "window_minutes"
                        case resetsAt = "resets_at"
                    }
                }
                let primary: Window?
                let secondary: Window?
                let planType: String?

                enum CodingKeys: String, CodingKey {
                    case primary
                    case secondary
                    case planType = "plan_type"
                }
            }
            let rateLimits: RateLimits?

            enum CodingKeys: String, CodingKey {
                case rateLimits = "rate_limits"
            }
        }
        let payload: Payload?
    }

    private let lock = NSLock()
    private var lastSuccessReport: QuotaReport?
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: cfg)
    }

    public func collect(machineId: String, now: Date) async throws -> [QuotaReport] {
        let spend = LocalSpendScanner.shared.collectCodexSpend(now: now)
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
        let codexHome = resolveCodexHome()
        let authPath = "\(codexHome)/auth.json"
        let auth = loadAuthFile(at: authPath)

        let rawAccountId = auth?.tokens?.accountId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedAccountId: String
        if let rawAccountId, !rawAccountId.isEmpty {
            derivedAccountId = "codex-\(AdapterUtilities.shortHash(rawAccountId))"
        } else {
            derivedAccountId = "codex-main"
        }

        guard let accessToken = auth?.tokens?.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !accessToken.isEmpty else {
            if let sessionReport = loadSessionFallback(
                codexHome: codexHome,
                machineId: machineId,
                accountId: derivedAccountId,
                now: now,
                note: "未检测到 auth.json Token，已回退读取本地会话缓存"
            ) {
                return sessionReport
            }
            return QuotaReport(
                machineId: machineId,
                accountId: derivedAccountId,
                accountLabel: "Codex",
                provider: .codex,
                plan: "Plus",
                status: .authExpired,
                errorMessage: "未检测到 Codex 登录态（请先安装并运行 codex login）",
                windows: [],
                costUsdToday: 0,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: .localTokenApi
            )
        }

        do {
            let report = try await fetchLiveUsage(
                accessToken: accessToken,
                chatgptAccountHeader: rawAccountId,
                machineId: machineId,
                accountId: derivedAccountId,
                now: now
            )
            lock.withLock {
                lastSuccessReport = report
            }
            return report
        } catch let apiError as CodexAPIError {
            switch apiError {
            case .unauthorized:
                return QuotaReport(
                    machineId: machineId,
                    accountId: derivedAccountId,
                    accountLabel: "Codex",
                    provider: .codex,
                    plan: "Plus",
                    status: .authExpired,
                    errorMessage: "Codex 登录态已过期，请在终端重新运行 codex login",
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .localTokenApi
                )
            case .rateLimited, .httpError, .invalidPayload:
                return fallbackReport(
                    codexHome: codexHome,
                    machineId: machineId,
                    accountId: derivedAccountId,
                    now: now,
                    reason: apiError.localizedDescription
                )
            }
        } catch {
            return fallbackReport(
                codexHome: codexHome,
                machineId: machineId,
                accountId: derivedAccountId,
                now: now,
                reason: "Codex 接口网络异常: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Live API & Parser

    private enum CodexAPIError: Error, LocalizedError {
        case unauthorized
        case rateLimited
        case httpError(Int)
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .unauthorized:
                return "Codex 登录态已过期"
            case .rateLimited:
                return "Codex 接口限流，显示最近缓存"
            case .httpError(let code):
                return "Codex 接口返回 HTTP \(code)"
            case .invalidPayload:
                return "Codex 接口返回结构异常"
            }
        }
    }

    private func fetchLiveUsage(
        accessToken: String,
        chatgptAccountHeader: String?,
        machineId: String,
        accountId: String,
        now: Date
    ) async throws -> QuotaReport {
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            throw CodexAPIError.invalidPayload
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let chatgptAccountHeader, !chatgptAccountHeader.isEmpty {
            request.setValue(chatgptAccountHeader, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AgentCalendar/0.1", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CodexAPIError.invalidPayload
        }

        switch http.statusCode {
        case 200...299:
            do {
                return try Self.parseUsageResponse(
                    data,
                    machineId: machineId,
                    accountId: accountId,
                    now: now
                )
            } catch {
                throw CodexAPIError.invalidPayload
            }
        case 401, 403:
            throw CodexAPIError.unauthorized
        case 429:
            throw CodexAPIError.rateLimited
        default:
            throw CodexAPIError.httpError(http.statusCode)
        }
    }

    public static func parseUsageResponse(
        _ data: Data,
        machineId: String,
        accountId: String,
        now: Date
    ) throws -> QuotaReport {
        let decoded = try JSONDecoder().decode(CodexUsageAPIResponse.self, from: data)
        let plan = AdapterUtilities.capitalizePlan(decoded.planType ?? "Plus")
        var windows: [QuotaWindow] = []

        if let primary = decoded.rateLimit?.primaryWindow {
            let winType = mapWindowSeconds(primary.limitWindowSeconds, defaultType: .h5)
            let pct = clampAndRoundPercent(primary.usedPercent ?? 0)
            let resetStr = primary.resetAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: winType,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        if let secondary = decoded.rateLimit?.secondaryWindow {
            let winType = mapWindowSeconds(secondary.limitWindowSeconds, defaultType: .d7)
            let pct = clampAndRoundPercent(secondary.usedPercent ?? 0)
            let resetStr = secondary.resetAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: winType,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Codex",
            provider: .codex,
            plan: plan,
            status: .ok,
            errorMessage: nil,
            windows: windows,
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )
    }

    // MARK: - Local Auth & Session JSONL Fallback

    private func resolveCodexHome() -> String {
        if let envHome = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envHome.isEmpty {
            return NSString(string: envHome).expandingTildeInPath
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.codex"
    }

    private func loadAuthFile(at path: String) -> CodexAuthFile? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return try? JSONDecoder().decode(CodexAuthFile.self, from: data)
    }

    private func fallbackReport(
        codexHome: String,
        machineId: String,
        accountId: String,
        now: Date,
        reason: String
    ) -> QuotaReport {
        if let cached = lock.withLock({ lastSuccessReport }) {
            return QuotaReport(
                machineId: machineId,
                accountId: cached.accountId,
                accountLabel: cached.accountLabel,
                provider: .codex,
                plan: cached.plan,
                status: .stale,
                errorMessage: reason,
                windows: cached.windows,
                costUsdToday: cached.costUsdToday,
                fetchedAt: ISO8601Helper.formatFractional(now),
                source: cached.source
            )
        }

        if let sessionReport = loadSessionFallback(
            codexHome: codexHome,
            machineId: machineId,
            accountId: accountId,
            now: now,
            note: "已回退读取本地 Codex 会话缓存"
        ) {
            return sessionReport
        }

        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Codex",
            provider: .codex,
            plan: "Plus",
            status: .error,
            errorMessage: reason,
            windows: [],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )
    }

    private func loadSessionFallback(
        codexHome: String,
        machineId: String,
        accountId: String,
        now: Date,
        note: String
    ) -> QuotaReport? {
        let sessionsURL = URL(fileURLWithPath: "\(codexHome)/sessions")
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var files: [(url: URL, modDate: Date)] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
            files.append((fileURL, values?.contentModificationDate ?? .distantPast))
        }
        files.sort { $0.modDate > $1.modDate }

        for entry in files.prefix(10) {
            guard let content = Self.readTailUTF8(of: entry.url) else { continue }
            for line in content.split(separator: "\n").reversed() {
                guard line.contains("rate_limits"),
                      let lineData = String(line).data(using: .utf8),
                      let parsed = Self.parseSessionRateLimitsLine(
                          lineData,
                          machineId: machineId,
                          accountId: accountId,
                          now: now,
                          note: note
                      ) else {
                    continue
                }
                return parsed
            }
        }
        return nil
    }

    static func readTailUTF8(of url: URL, maxBytes: Int = 128 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd() else {
            return nil
        }

        let isTruncated = fileSize > UInt64(maxBytes)
        let offset: UInt64 = isTruncated ? (fileSize - UInt64(maxBytes)) : 0
        do {
            try handle.seek(toOffset: offset)
        } catch {
            return nil
        }

        let data = handle.readDataToEndOfFile()
        guard !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if isTruncated, let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        }
        return text
    }

    public static func parseSessionRateLimitsLine(
        _ data: Data,
        machineId: String,
        accountId: String,
        now: Date,
        note: String = "已回退读取本地 Codex 会话缓存"
    ) -> QuotaReport? {
        guard let event = try? JSONDecoder().decode(SessionEventLine.self, from: data),
              let rl = event.payload?.rateLimits else {
            return nil
        }

        var windows: [QuotaWindow] = []
        if let primary = rl.primary {
            let winType = mapWindowSeconds(primary.windowMinutes.map { $0 * 60 }, defaultType: .h5)
            let pct = clampAndRoundPercent(primary.usedPercent ?? 0)
            let resetStr = primary.resetsAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: winType,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }
        if let secondary = rl.secondary {
            let winType = mapWindowSeconds(secondary.windowMinutes.map { $0 * 60 }, defaultType: .d7)
            let pct = clampAndRoundPercent(secondary.usedPercent ?? 0)
            let resetStr = secondary.resetsAt.map { ISO8601Helper.format(Date(timeIntervalSince1970: $0)) } ?? ""
            windows.append(QuotaWindow(
                windowType: winType,
                used: pct,
                limit: 100,
                unit: .ratio,
                resetAt: resetStr
            ))
        }

        guard !windows.isEmpty else { return nil }
        return QuotaReport(
            machineId: machineId,
            accountId: accountId,
            accountLabel: "Codex",
            provider: .codex,
            plan: AdapterUtilities.capitalizePlan(rl.planType ?? "Plus"),
            status: .stale,
            errorMessage: note,
            windows: windows,
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .logEstimate
        )
    }

    private static func mapWindowSeconds(_ seconds: Int?, defaultType: WindowType) -> WindowType {
        guard let seconds else { return defaultType }
        if seconds <= 21_600 { return .h5 }
        if seconds <= 90_000 { return .daily }
        if seconds <= 700_000 { return .d7 }
        return .monthly
    }

    private static func clampAndRoundPercent(_ raw: Double) -> Double {
        let clamped = min(100, max(0, raw))
        return (clamped * 10).rounded() / 10
    }
}
