import Foundation
import Network

public enum HubServerError: Error, LocalizedError {
    case invalidPort(UInt16)
    case listenerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let p): return "Invalid Hub port: \(p)"
        case .listenerFailed(let msg): return "Hub HTTP listener failed: \(msg)"
        }
    }
}

private struct ParsedHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

/// Embedded lightweight HTTP/1.1 + SSE Hub server built on Apple `Network.NWListener`.
public final class HubHTTPServer: @unchecked Sendable {
    private let store: SQLiteQuotaStore
    private let config: AppConfig
    private let broadcaster = SSEBroadcaster()
    private let queue = DispatchQueue(label: "com.agentcalendar.hub-http", attributes: .concurrent)
    private let lock = NSLock()

    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var onRefreshRequested: (@Sendable () async -> Void)?
    private var pendingBroadcastItem: DispatchWorkItem?

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        return enc
    }()

    public init(
        store: SQLiteQuotaStore,
        config: AppConfig,
        onRefreshRequested: (@Sendable () async -> Void)? = nil
    ) {
        self.store = store
        self.config = config
        self.onRefreshRequested = onRefreshRequested
    }

    public func setRefreshHandler(_ handler: @escaping @Sendable () async -> Void) {
        lock.withLock {
            onRefreshRequested = handler
        }
    }

    public var actualPort: UInt16 {
        lock.withLock { boundPort }
    }

    public var sseClientCount: Int {
        broadcaster.clientCount
    }

    @discardableResult
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        if config.hubBindHost == "127.0.0.1" || config.hubBindHost == "localhost" {
            params.requiredInterfaceType = .loopback
        }

        let listener: NWListener
        if config.hubPort == 0 {
            listener = try NWListener(using: params)
        } else if let nwPort = NWEndpoint.Port(rawValue: config.hubPort) {
            listener = try NWListener(using: params, on: nwPort)
        } else {
            throw HubServerError.invalidPort(config.hubPort)
        }

        self.lock.withLock {
            self.listener = listener
        }
        broadcaster.startHeartbeat()

        let port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = LockedFlag()

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let resolvedPort = listener.port?.rawValue ?? self?.config.hubPort ?? 0
                    self?.lock.withLock {
                        self?.boundPort = resolvedPort
                    }
                    if resumed.setIfFalse() {
                        continuation.resume(returning: resolvedPort)
                    }
                case .failed(let error):
                    if resumed.setIfFalse() {
                        continuation.resume(throwing: HubServerError.listenerFailed(error.localizedDescription))
                    }
                case .cancelled:
                    if resumed.setIfFalse() {
                        continuation.resume(throwing: HubServerError.listenerFailed("Listener cancelled"))
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            listener.start(queue: self.queue)
        }

        return port
    }

    public func stop() {
        let current = lock.withLock { () -> NWListener? in
            pendingBroadcastItem?.cancel()
            pendingBroadcastItem = nil
            let l = listener
            listener = nil
            return l
        }
        current?.cancel()
        broadcaster.stopAll()
    }

    public func broadcastLatest() {
        guard broadcaster.clientCount > 0 else { return }
        guard let data = try? encodedAggregatedResponse() else { return }
        broadcaster.broadcast(event: "quota_update", jsonData: data)
    }

    public func scheduleBroadcastLatest(debounceSeconds: TimeInterval = 0.15) {
        guard broadcaster.clientCount > 0 else { return }
        lock.withLock {
            pendingBroadcastItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    self.pendingBroadcastItem = nil
                }
                self.broadcastLatest()
            }
            pendingBroadcastItem = item
            queue.asyncAfter(deadline: .now() + debounceSeconds, execute: item)
        }
    }

    // MARK: - Connection & HTTP Framing

    private func handleNewConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let chunk, !chunk.isEmpty {
                accumulated.append(chunk)
            }

            // Cap buffer at 4 MB to avoid unbounded memory growth.
            if accumulated.count > 4 * 1024 * 1024 {
                self.sendResponse(
                    on: connection,
                    statusCode: 413,
                    statusText: "Payload Too Large",
                    body: Data("{\"error\":\"payload_too_large\"}".utf8)
                )
                return
            }

            if let parsed = self.tryParseHTTPRequest(accumulated) {
                self.routeRequest(parsed, on: connection)
                return
            }

            if isComplete {
                connection.cancel()
                return
            }

            self.receiveRequest(on: connection, buffer: accumulated)
        }
    }

    private func tryParseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else {
            return nil
        }

        let headerData = data.subdata(in: data.startIndex..<headerRange.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        let availableBodyBytes = data.count - bodyStart
        guard availableBodyBytes >= contentLength else {
            return nil
        }

        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    // MARK: - Routing

    private func routeRequest(_ req: ParsedHTTPRequest, on connection: NWConnection) {
        switch (req.method, req.path) {
        case ("GET", "/health"):
            let payload: [String: String] = [
                "status": "ok",
                "role": config.role.rawValue
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{\"status\":\"ok\"}".utf8)
            sendResponse(on: connection, statusCode: 200, statusText: "OK", body: data)

        case ("POST", "/api/v1/quotas/report"):
            guard isAuthorized(req.headers) else {
                sendJSONError(on: connection, statusCode: 401, statusText: "Unauthorized", code: "unauthorized", message: "Invalid or missing Bearer token")
                return
            }

            do {
                let reports = try QuotaReport.decodeFlexiblePayload(from: req.body)
                guard !reports.isEmpty else {
                    sendJSONError(on: connection, statusCode: 400, statusText: "Bad Request", code: "empty_reports", message: "No quota reports provided")
                    return
                }
                try store.ingest(reports: reports, receivedAt: Date(), updateMachineLastSeen: true)
                scheduleBroadcastLatest()
                let ack = Data("{\"accepted\":\(reports.count)}".utf8)
                sendResponse(on: connection, statusCode: 200, statusText: "OK", body: ack)
            } catch {
                sendJSONError(on: connection, statusCode: 400, statusText: "Bad Request", code: "invalid_payload", message: error.localizedDescription)
            }

        case ("GET", "/api/v1/quotas/latest"):
            do {
                let data = try encodedAggregatedResponse()
                sendResponse(on: connection, statusCode: 200, statusText: "OK", body: data)
            } catch {
                sendJSONError(on: connection, statusCode: 500, statusText: "Internal Server Error", code: "aggregate_failed", message: error.localizedDescription)
            }

        case ("GET", "/api/v1/stream/quotas"):
            do {
                let initialData = try encodedAggregatedResponse()
                broadcaster.addClient(connection, initialEvent: "quota_update", initialData: initialData)
            } catch {
                sendJSONError(on: connection, statusCode: 500, statusText: "Internal Server Error", code: "stream_init_failed", message: error.localizedDescription)
            }

        case ("POST", "/api/v1/collector/refresh"):
            guard isAuthorized(req.headers) else {
                sendJSONError(on: connection, statusCode: 401, statusText: "Unauthorized", code: "unauthorized", message: "Invalid or missing Bearer token")
                return
            }
            let handler = lock.withLock { onRefreshRequested }
            if let handler {
                Task.detached {
                    await handler()
                }
            }
            sendResponse(on: connection, statusCode: 202, statusText: "Accepted", body: Data("{\"status\":\"refresh_scheduled\"}".utf8))

        default:
            sendJSONError(on: connection, statusCode: 404, statusText: "Not Found", code: "not_found", message: "Route not found: \(req.method) \(req.path)")
        }
    }

    private func isAuthorized(_ headers: [String: String]) -> Bool {
        guard let expectedToken = config.hubReportToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedToken.isEmpty else {
            return true
        }
        guard let authHeader = headers["authorization"] else {
            return false
        }
        let prefix = "Bearer "
        guard authHeader.hasPrefix(prefix) else {
            return false
        }
        let provided = String(authHeader.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return provided == expectedToken
    }

    private func encodedAggregatedResponse() throws -> Data {
        let onlyMachineId: String? = (config.role == .allInOne && !config.isMultiMacSharingEnabled)
            ? config.machineId
            : nil
        let aggregated = try QuotaAggregator.aggregate(
            store: store,
            now: Date(),
            offlineThresholdSeconds: config.offlineThresholdSeconds,
            onlyMachineId: onlyMachineId
        )
        return try encoder.encode(aggregated)
    }

    private func sendJSONError(
        on connection: NWConnection,
        statusCode: Int,
        statusText: String,
        code: String,
        message: String
    ) {
        let obj: [String: String] = ["error": code, "message": message]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{\"error\":\"\(code)\"}".utf8)
        sendResponse(on: connection, statusCode: statusCode, statusText: statusText, body: data)
    }

    private func sendResponse(
        on connection: NWConnection,
        statusCode: Int,
        statusText: String,
        contentType: String = "application/json; charset=utf-8",
        body: Data
    ) {
        let headers = [
            "HTTP/1.1 \(statusCode) \(statusText)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store",
            "",
            ""
        ].joined(separator: "\r\n")

        var packet = Data(headers.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setIfFalse() -> Bool {
        lock.withLock {
            if flag { return false }
            flag = true
            return true
        }
    }
}
