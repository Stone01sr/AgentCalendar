import Foundation

/// Real quota collector for **Antigravity (`agy`)** via `agy usage --json`.
///
/// Emits one independent `QuotaReport` card per model group (e.g. `agy-gemini` for
/// Gemini Models and `agy-3p` for Claude and GPT models).
public final class AgyAdapter: QuotaAdapter, @unchecked Sendable {
    public let adapterName = "agy"
    public let defaultProvider: Provider? = .agy

    private struct AgyUsageOutput: Decodable {
        struct CommandBlock: Decodable {
            struct DataBlock: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String?
                        let name: String?
                        let window: String?
                        let remainingFraction: Double?
                        let resetTime: String?

                        enum CodingKeys: String, CodingKey {
                            case id
                            case name
                            case window
                            case remainingFraction = "remaining_fraction"
                            case resetTime = "reset_time"
                        }
                    }

                    let name: String
                    let buckets: [Bucket]
                }

                let groups: [Group]?
            }

            let data: DataBlock?
        }

        let status: String?
        let response: String?
        let command: CommandBlock?
    }

    public init() {}

    public func collect(machineId: String, now: Date) async throws -> [QuotaReport] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = AdapterUtilities.findExecutable(
            named: "agy",
            envOverrideKey: "AGENT_CALENDAR_AGY_PATH",
            extraCandidates: [
                "\(home)/.local/bin/agy",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy"
            ]
        ) else {
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: .error,
                    errorMessage: "未找到 agy CLI（请确认已安装 agy 或设置 AGENT_CALENDAR_AGY_PATH）",
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }

        let output: ProcessOutput
        do {
            output = try await AdapterUtilities.runProcess(
                executablePath: agyPath,
                arguments: ["usage", "--json"],
                extraPATH: ["\(home)/.local/bin"],
                timeoutSeconds: 15
            )
        } catch {
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: .error,
                    errorMessage: error.localizedDescription,
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }

        guard output.exitCode == 0 else {
            let errDetail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = errDetail.isEmpty ? output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : errDetail
            let isAuth = combined.localizedCaseInsensitiveContains("login") || combined.localizedCaseInsensitiveContains("auth")
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: isAuth ? .authExpired : .error,
                    errorMessage: combined.isEmpty ? "agy usage 执行失败 (exit \(output.exitCode))" : String(combined.prefix(160)),
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }

        guard let jsonData = extractJSONPayload(from: output.stdout) else {
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: .error,
                    errorMessage: "无法解析 agy usage --json 输出",
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }

        do {
            let reports = try Self.parseUsageJSON(jsonData, machineId: machineId, now: now)
            let spend = LocalSpendScanner.shared.collectAgySpendByGroup(now: now)
            return reports.map { report in
                let buckets = spend.bucketsByGroup[report.accountId] ?? []
                let todayUsd = spend.todayCostByGroup[report.accountId] ?? 0
                return QuotaReport(
                    machineId: report.machineId,
                    accountId: report.accountId,
                    accountLabel: report.accountLabel,
                    provider: report.provider,
                    plan: report.plan,
                    status: report.status,
                    errorMessage: report.errorMessage,
                    windows: report.windows,
                    costUsdToday: todayUsd,
                    fetchedAt: report.fetchedAt,
                    source: report.source,
                    hourlySpend: buckets
                )
            }
        } catch {
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: .error,
                    errorMessage: "agy usage JSON 解码失败: \(error.localizedDescription)",
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }
    }

    public static func parseUsageJSON(
        _ data: Data,
        machineId: String,
        now: Date
    ) throws -> [QuotaReport] {
        let decoded = try JSONDecoder().decode(AgyUsageOutput.self, from: data)
        if let statusStr = decoded.status?.uppercased(), statusStr != "SUCCESS" {
            let msg = decoded.response?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "agy usage 返回状态 \(statusStr)"
            let isAuth = msg.localizedCaseInsensitiveContains("login") || msg.localizedCaseInsensitiveContains("auth")
            return [
                QuotaReport(
                    machineId: machineId,
                    accountId: "agy-cli",
                    accountLabel: "Antigravity (agy)",
                    provider: .agy,
                    plan: "Antigravity",
                    status: isAuth ? .authExpired : .error,
                    errorMessage: msg,
                    windows: [],
                    costUsdToday: 0,
                    fetchedAt: ISO8601Helper.formatFractional(now),
                    source: .cliStatus
                )
            ]
        }

        let groups = decoded.command?.data?.groups ?? []
        let fetchedAt = ISO8601Helper.formatFractional(now)
        var reports: [QuotaReport] = []

        for group in groups {
            let (accountId, label) = mapGroupIdentity(group.name)
            var windows: [QuotaWindow] = []

            for bucket in group.buckets {
                guard let winType = mapWindowType(bucket.window) else { continue }
                let remaining = min(1.0, max(0.0, bucket.remainingFraction ?? 1.0))
                let usedPct = ((1.0 - remaining) * 1000.0).rounded() / 10.0

                let resetStr: String
                if let rawReset = bucket.resetTime?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawReset.isEmpty,
                   let parsedDate = ISO8601Helper.parse(rawReset) {
                    resetStr = ISO8601Helper.format(parsedDate)
                } else {
                    resetStr = ""
                }

                windows.append(QuotaWindow(
                    windowType: winType,
                    used: min(100, max(0, usedPct)),
                    limit: 100,
                    unit: .ratio,
                    resetAt: resetStr
                ))
            }

            windows.sort { $0.windowType.sortOrder < $1.windowType.sortOrder }

            reports.append(QuotaReport(
                machineId: machineId,
                accountId: accountId,
                accountLabel: label,
                provider: .agy,
                plan: "Antigravity",
                status: .ok,
                errorMessage: nil,
                windows: windows,
                costUsdToday: 0,
                fetchedAt: fetchedAt,
                source: .cliStatus
            ))
        }

        if reports.isEmpty {
            reports.append(QuotaReport(
                machineId: machineId,
                accountId: "agy-cli",
                accountLabel: "Antigravity (agy)",
                provider: .agy,
                plan: "Antigravity",
                status: .stale,
                errorMessage: "agy usage 未返回任何模型配额分组",
                windows: [],
                costUsdToday: 0,
                fetchedAt: fetchedAt,
                source: .cliStatus
            ))
        }

        return reports
    }

    private func extractJSONPayload(from stdout: String) -> Data? {
        if let firstBrace = stdout.firstIndex(of: "{"),
           let lastBrace = stdout.lastIndex(of: "}"),
           firstBrace <= lastBrace {
            let slice = String(stdout[firstBrace...lastBrace])
            return slice.data(using: .utf8)
        }
        return stdout.data(using: .utf8)
    }

    private static func mapGroupIdentity(_ groupName: String) -> (accountId: String, label: String) {
        let lower = groupName.lowercased()
        if lower.contains("gemini") {
            return ("agy-gemini", "Antigravity · Gemini")
        }
        if lower.contains("claude") || lower.contains("gpt") || lower.contains("3p") {
            return ("agy-3p", "Antigravity · 3P")
        }
        let slug = lower
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let suffix = slug.isEmpty ? "default" : slug
        return ("agy-\(suffix)", "Antigravity · \(groupName)")
    }

    private static func mapWindowType(_ raw: String?) -> WindowType? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "5h", "five_hour":
            return .h5
        case "weekly", "7d", "seven_day":
            return .d7
        case "daily", "24h":
            return .daily
        case "monthly", "30d":
            return .monthly
        default:
            return nil
        }
    }
}
