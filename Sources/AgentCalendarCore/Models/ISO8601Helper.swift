import Foundation

/// Thread-safe ISO-8601 date formatting and parsing helpers (UTC `Z`) with cached formatters.
public enum ISO8601Helper {
    private static let lock = NSLock()

    nonisolated(unsafe) private static let formatStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let formatFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let parseFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let parseStandardFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func format(_ date: Date) -> String {
        lock.withLock {
            formatStandard.string(from: date)
        }
    }

    public static func formatFractional(_ date: Date) -> String {
        lock.withLock {
            formatFractionalFormatter.string(from: date)
        }
    }

    public static func parse(_ string: String) -> Date? {
        guard !string.isEmpty else { return nil }
        return lock.withLock {
            if let date = parseFractionalFormatter.date(from: string) {
                return date
            }
            return parseStandardFormatter.date(from: string)
        }
    }
}
