import Foundation

/// Protocol implemented by all AI Agent quota collectors.
///
/// ZERO-CREDENTIAL PRINCIPLE:
/// Implementations must read API keys, OAuth tokens, cookies, and Keychain items
/// strictly locally inside `collect(...)`, and MUST NEVER include any credentials,
/// secrets, or raw authorization headers in the returned `QuotaReport` payloads.
public protocol QuotaAdapter: Sendable {
    var adapterName: String { get }
    var defaultProvider: Provider? { get }
    func collect(machineId: String, now: Date) async throws -> [QuotaReport]
}
