import Foundation

public enum ReporterError: Error, LocalizedError {
    case invalidURL(String)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "Invalid Hub URL: \(raw)"
        case .httpError(let code, let body): return "Hub rejected report (HTTP \(code)): \(body)"
        }
    }
}

/// HTTP client used by Collectors to POST sanitized `QuotaReport` batches to Hub.
public final class QuotaReporterClient: @unchecked Sendable {
    private let hubUrl: String
    private let token: String?
    private let session: URLSession
    private let encoder = JSONEncoder()

    public init(hubUrl: String, token: String?) {
        self.hubUrl = hubUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: config)
    }

    public func send(reports: [QuotaReport]) async throws {
        guard !reports.isEmpty else { return }
        let endpoint = "\(hubUrl)/api/v1/quotas/report"
        guard let url = URL(string: endpoint) else {
            throw ReporterError.invalidURL(endpoint)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try encoder.encode(reports)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ReporterError.httpError(-1, "Non-HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ReporterError.httpError(http.statusCode, body)
        }
    }
}
