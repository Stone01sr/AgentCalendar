import Foundation

public enum HubConnectionState: Sendable, Equatable {
    case connecting
    case connected
    case disconnected(String)
}

/// Subscribes to Hub's `GET /api/v1/stream/quotas` SSE endpoint and provides
/// REST fallback (`GET /api/v1/quotas/latest`) plus manual refresh trigger.
public final class HubStreamClient: @unchecked Sendable {
    private let hubUrl: String
    private let token: String?
    private let decoder = JSONDecoder()

    private let restSession: URLSession
    private let streamSession: URLSession

    private let lock = NSLock()
    private var streamTask: Task<Void, Never>?
    private var onUpdate: (@Sendable (AggregatedQuotasResponse) -> Void)?
    private var onStateChange: (@Sendable (HubConnectionState) -> Void)?

    public init(hubUrl: String, token: String?) {
        self.hubUrl = hubUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.token = token?.trimmingCharacters(in: .whitespacesAndNewlines)

        let restConfig = URLSessionConfiguration.ephemeral
        restConfig.timeoutIntervalForRequest = 10
        restConfig.timeoutIntervalForResource = 15
        self.restSession = URLSession(configuration: restConfig)

        let sseConfig = URLSessionConfiguration.ephemeral
        sseConfig.timeoutIntervalForRequest = 300
        sseConfig.timeoutIntervalForResource = 86400
        self.streamSession = URLSession(configuration: sseConfig)
    }

    public func start(
        onUpdate: @escaping @Sendable (AggregatedQuotasResponse) -> Void,
        onStateChange: @escaping @Sendable (HubConnectionState) -> Void
    ) {
        lock.withLock {
            self.onUpdate = onUpdate
            self.onStateChange = onStateChange
            self.streamTask?.cancel()
            self.streamTask = Task.detached { [weak self] in
                await self?.runLoop()
            }
        }
    }

    public func stop() {
        let task = lock.withLock {
            let t = streamTask
            streamTask = nil
            return t
        }
        task?.cancel()
    }

    public func fetchLatest() async throws -> AggregatedQuotasResponse {
        guard let url = URL(string: "\(hubUrl)/api/v1/quotas/latest") else {
            throw URLError(.badURL)
        }
        let (data, response) = try await restSession.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try decoder.decode(AggregatedQuotasResponse.self, from: data)
    }

    public func triggerRemoteRefresh() async {
        guard let url = URL(string: "\(hubUrl)/api/v1/collector/refresh") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        _ = try? await restSession.data(for: req)
    }

    private func runLoop() async {
        var backoffSeconds: Double = 1

        while !Task.isCancelled {
            notifyState(.connecting)

            // Fetch latest REST snapshot immediately so UI populates even before first SSE frame
            if let snapshot = try? await fetchLatest() {
                notifyUpdate(snapshot)
            }

            guard let url = URL(string: "\(hubUrl)/api/v1/stream/quotas") else {
                notifyState(.disconnected("Invalid Hub URL"))
                return
            }

            var req = URLRequest(url: url)
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

            do {
                let (bytes, response) = try await streamSession.bytes(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }

                notifyState(.connected)
                backoffSeconds = 1

                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if line.hasPrefix(":") || line.hasPrefix("event:") || line.isEmpty {
                        continue
                    }
                    if line.hasPrefix("data:") {
                        let value = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if let data = value.data(using: .utf8),
                           let decoded = try? decoder.decode(AggregatedQuotasResponse.self, from: data) {
                            notifyUpdate(decoded)
                        }
                    }
                }
            } catch {
                if Task.isCancelled { break }
                notifyState(.disconnected(error.localizedDescription))
            }

            try? await Task.sleep(nanoseconds: UInt64(backoffSeconds * 1_000_000_000))
            backoffSeconds = min(8, backoffSeconds * 2)
        }
    }

    private func notifyUpdate(_ response: AggregatedQuotasResponse) {
        let handler = lock.withLock { onUpdate }
        handler?(response)
    }

    private func notifyState(_ state: HubConnectionState) {
        let handler = lock.withLock { onStateChange }
        handler?(state)
    }
}
