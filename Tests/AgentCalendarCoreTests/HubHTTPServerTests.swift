import Foundation
import Testing
@testable import AgentCalendarCore

@Suite("HubHTTPServer Tests")
struct HubHTTPServerTests {
    @Test("Bearer auth enforcement, POST ingest, GET latest, and SSE initial + live push")
    func httpAndSSEEndToEnd() async throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let config = AppConfig(
            role: .hub,
            machineId: "hub-test",
            hubBindHost: "127.0.0.1",
            hubPort: 0,
            hubReportToken: "secret-token-xyz",
            databasePath: ":memory:"
        )
        let server = HubHTTPServer(store: store, config: config)
        let port = try await server.start()
        defer { server.stop() }

        let base = "http://127.0.0.1:\(port)"
        let session = URLSession(configuration: .ephemeral)

        // 1. Health check
        let (healthData, healthResp) = try await session.data(from: URL(string: "\(base)/health")!)
        let healthHTTP = try #require(healthResp as? HTTPURLResponse)
        #expect(healthHTTP.statusCode == 200)
        #expect(String(decoding: healthData, as: UTF8.self).contains("\"ok\""))

        // 2. Unauthorized POST rejected with 401
        let now = Date()
        let report = QuotaReport(
            machineId: "mac-worker-1",
            accountId: "codex-plus-main",
            accountLabel: "OpenAI Codex",
            provider: .codex,
            plan: "Plus",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(
                    windowType: .h5,
                    used: 25,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(now.addingTimeInterval(3600))
                )
            ],
            costUsdToday: 1.2,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .mock
        )
        let reportBody = try JSONEncoder().encode([report])

        var unauthorizedReq = URLRequest(url: URL(string: "\(base)/api/v1/quotas/report")!)
        unauthorizedReq.httpMethod = "POST"
        unauthorizedReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unauthorizedReq.httpBody = reportBody
        let (_, unauthResp) = try await session.data(for: unauthorizedReq)
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // 3. Connect SSE stream and verify initial frame + live push after POST
        let sseSession = URLSession(configuration: .ephemeral)
        var sseReq = URLRequest(url: URL(string: "\(base)/api/v1/stream/quotas")!)
        sseReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, sseResp) = try await sseSession.bytes(for: sseReq)
        #expect((sseResp as? HTTPURLResponse)?.statusCode == 200)

        var iterator = bytes.lines.makeAsyncIterator()
        var initialPayloadLine: String?
        while let line = try await iterator.next() {
            if line.hasPrefix("data:") {
                initialPayloadLine = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        let initialData = try #require(initialPayloadLine?.data(using: .utf8))
        let initialAgg = try JSONDecoder().decode(AggregatedQuotasResponse.self, from: initialData)
        #expect(initialAgg.accounts.isEmpty)

        // 4. Authorized POST triggers SSE push
        let reporter = QuotaReporterClient(hubUrl: base, token: "secret-token-xyz")
        try await reporter.send(reports: [report])

        var pushedPayloadLine: String?
        while let line = try await iterator.next() {
            if line.hasPrefix("data:") {
                pushedPayloadLine = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        let pushedData = try #require(pushedPayloadLine?.data(using: .utf8))
        let pushedAgg = try JSONDecoder().decode(AggregatedQuotasResponse.self, from: pushedData)
        #expect(pushedAgg.accounts.count == 1)
        #expect(pushedAgg.accounts[0].accountId == "codex-plus-main")

        // 5. GET /api/v1/quotas/latest matches
        let (latestData, latestResp) = try await session.data(from: URL(string: "\(base)/api/v1/quotas/latest")!)
        #expect((latestResp as? HTTPURLResponse)?.statusCode == 200)
        let latestAgg = try JSONDecoder().decode(AggregatedQuotasResponse.self, from: latestData)
        #expect(latestAgg.accounts.count == 1)
        #expect(latestAgg.accounts[0].window(.h5)?.usedPercent == 25)
    }

    @Test("HubStreamClient receives live SSE updates without relying on blank lines")
    func hubStreamClientReceivesLiveUpdates() async throws {
        let store = try SQLiteQuotaStore(databasePath: ":memory:")
        let config = AppConfig(
            role: .hub,
            machineId: "hub-stream-test",
            hubBindHost: "127.0.0.1",
            hubPort: 0,
            hubReportToken: nil,
            databasePath: ":memory:"
        )
        let server = HubHTTPServer(store: store, config: config)
        let port = try await server.start()
        defer { server.stop() }

        let base = "http://127.0.0.1:\(port)"
        let streamClient = HubStreamClient(hubUrl: base, token: nil)
        defer { streamClient.stop() }

        let box = UpdatesBox()
        streamClient.start(
            onUpdate: { response in
                box.append(response)
            },
            onStateChange: { _ in }
        )

        // Wait until SSE client is connected and initial update arrives
        for _ in 0..<40 {
            if server.sseClientCount > 0 && !box.snapshot().isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(server.sseClientCount == 1)

        // POST a report and assert HubStreamClient receives the pushed update via SSE
        let now = Date()
        let report = QuotaReport(
            machineId: "mac-sse",
            accountId: "claude-sse",
            accountLabel: "Claude Code",
            provider: .claude,
            plan: "Pro",
            status: .ok,
            errorMessage: nil,
            windows: [
                QuotaWindow(
                    windowType: .h5,
                    used: 61,
                    limit: 100,
                    unit: .ratio,
                    resetAt: ISO8601Helper.format(now.addingTimeInterval(3600))
                )
            ],
            costUsdToday: 0,
            fetchedAt: ISO8601Helper.formatFractional(now),
            source: .localTokenApi
        )

        let reporter = QuotaReporterClient(hubUrl: base, token: nil)
        try await reporter.send(reports: [report])

        var receivedAccount = false
        for _ in 0..<60 {
            if let latest = box.snapshot().last, latest.accounts.count == 1 {
                receivedAccount = true
                #expect(latest.accounts[0].accountId == "claude-sse")
                #expect(latest.accounts[0].window(.h5)?.usedPercent == 61)
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(receivedAccount == true)
    }
}

private final class UpdatesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AggregatedQuotasResponse] = []

    func append(_ item: AggregatedQuotasResponse) {
        lock.withLock {
            items.append(item)
        }
    }

    func snapshot() -> [AggregatedQuotasResponse] {
        lock.withLock { items }
    }
}
