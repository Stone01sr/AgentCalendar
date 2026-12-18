import Foundation

/// Generates RFC 5545 `.ics` calendar files for upcoming AI agent quota reset events.
public enum ICSExporter {
    public static func generate(from response: AggregatedQuotasResponse?, now: Date = Date()) -> String {
        let dtStamp = formatICSUTC(now)
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//AgentCalendar//QuotaTimeline//CN",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH"
        ]

        if let accounts = response?.accounts {
            for account in accounts {
                for window in account.windows {
                    guard let resetDate = window.resetDate else { continue }
                    let endDate = resetDate.addingTimeInterval(10 * 60)
                    let usedPct = Int(window.usedPercent.rounded())
                    let uid = "\(account.provider.rawValue)-\(account.accountId)-\(window.windowType.rawValue)-\(Int64(resetDate.timeIntervalSince1970))@agentcalendar.local"
                    let summary = escapeICS("\(account.accountLabel) \(window.windowType.displayTitle) 重置 (当前已用 \(usedPct)%)")
                    let description = escapeICS("账号: \(account.accountId) | 套餐: \(account.plan) | 来源: \(account.source.rawValue)")

                    lines.append("BEGIN:VEVENT")
                    lines.append("UID:\(uid)")
                    lines.append("DTSTAMP:\(dtStamp)")
                    lines.append("DTSTART:\(formatICSUTC(resetDate))")
                    lines.append("DTEND:\(formatICSUTC(endDate))")
                    lines.append("SUMMARY:\(summary)")
                    lines.append("DESCRIPTION:\(description)")
                    lines.append("END:VEVENT")
                }
            }
        }

        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func formatICSUTC(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func escapeICS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
