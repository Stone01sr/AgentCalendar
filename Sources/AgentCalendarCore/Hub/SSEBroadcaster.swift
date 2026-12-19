import Foundation
import Network

/// Manages active Server-Sent Events (SSE) clients over raw `NWConnection`s.
public final class SSEBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [UUID: NWConnection] = [:]
    private let queue = DispatchQueue(label: "com.agentcalendar.sse-broadcaster")
    private var heartbeatTimer: DispatchSourceTimer?
    private var heartbeatEnabled = false
    private var heartbeatInterval: TimeInterval = 60

    public init() {}

    public var clientCount: Int {
        lock.withLock { clients.count }
    }

    public func startHeartbeat(intervalSeconds: TimeInterval = 60) {
        lock.withLock {
            heartbeatEnabled = true
            heartbeatInterval = max(5, intervalSeconds)
            heartbeatTimer?.cancel()
            heartbeatTimer = nil
            if !clients.isEmpty {
                startHeartbeatTimerUnlocked()
            }
        }
    }

    public func stopAll() {
        let connectionsToClose: [NWConnection] = lock.withLock {
            heartbeatEnabled = false
            heartbeatTimer?.cancel()
            heartbeatTimer = nil
            let all = Array(clients.values)
            clients.removeAll()
            return all
        }
        for conn in connectionsToClose {
            conn.cancel()
        }
    }

    public func addClient(_ connection: NWConnection, initialEvent: String = "quota_update", initialData: Data) {
        let id = UUID()
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache",
            "Connection: keep-alive",
            "X-Accel-Buffering: no",
            "",
            ""
        ].joined(separator: "\r\n")

        let eventFrame = Self.formatEvent(name: initialEvent, data: initialData)
        var initialPayload = Data(header.utf8)
        initialPayload.append(eventFrame)

        lock.withLock {
            clients[id] = connection
            if heartbeatEnabled && heartbeatTimer == nil {
                startHeartbeatTimerUnlocked()
            }
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeClient(id)
            default:
                break
            }
        }

        connection.send(content: initialPayload, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.removeClient(id)
                connection.cancel()
            }
        })
    }

    public func broadcast(event: String = "quota_update", jsonData: Data) {
        let frame = Self.formatEvent(name: event, data: jsonData)
        sendDataToAll(frame)
    }

    private func sendRawToAll(_ text: String) {
        sendDataToAll(Data(text.utf8))
    }

    private func sendDataToAll(_ data: Data) {
        let snapshot: [(UUID, NWConnection)] = lock.withLock {
            Array(clients)
        }
        guard !snapshot.isEmpty else { return }

        for (id, conn) in snapshot {
            conn.send(content: data, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.removeClient(id)
                    conn.cancel()
                }
            })
        }
    }

    private func removeClient(_ id: UUID) {
        lock.withLock {
            _ = clients.removeValue(forKey: id)
            if clients.isEmpty {
                heartbeatTimer?.cancel()
                heartbeatTimer = nil
            }
        }
    }

    private func startHeartbeatTimerUnlocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + heartbeatInterval, repeating: heartbeatInterval)
        timer.setEventHandler { [weak self] in
            self?.sendRawToAll(": heartbeat\n\n")
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private static func formatEvent(name: String, data: Data) -> Data {
        let jsonString = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let text = "event: \(name)\ndata: \(jsonString)\n\n"
        return Data(text.utf8)
    }
}
