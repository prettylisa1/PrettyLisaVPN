import Foundation

// Explicit JSON nulls are required by the shared v4 support contract.
private struct Nullable<T: Codable & Sendable>: Codable, Sendable {
    let value: T?
    init(_ value: T?) { self.value = value }
    init(from decoder: Decoder) throws {
        value = try decoder.singleValueContainer().decode(T?.self)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

public struct PhoneDiagnostics: Codable, Sendable {
    private let platform: String, schema_version: Int, os_version: String
    private let collected_at: String, language: String, timezone: String
    private let frontend_version: String, backend_version: Nullable<String>, plan: Nullable<String>
    private let auth_session_id: Nullable<UUID>
    private struct VPN: Codable, Sendable {
        let phase: String, backend: String, tunnel: String
        let session_id: Nullable<UUID>, failure_code: Nullable<String>
    }
    private let vpn: VPN
    private let logs: PhoneJournal
    public var preview: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }

    @MainActor public init(version: String, server: String?, language: String, plan: String?, coordinator: VPNCoordinator) {
        platform = "IOS"; schema_version = 4
        let os = ProcessInfo.processInfo.operatingSystemVersion
        os_version = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        collected_at = ISO8601DateFormatter().string(from: Date())
        self.language = language
        timezone = TimeZone.current.identifier
        frontend_version = version; backend_version = Nullable(server)
        self.plan = Nullable(plan); auth_session_id = Nullable(nil)
        let phase: String
        switch coordinator.state {
        case .disconnected: phase = "DISCONNECTED"
        case .connecting: phase = "CONNECTING"
        case .verifying: phase = "VERIFYING_INTERNET"
        case .connected: phase = "CONNECTED"
        case .disconnecting: phase = "DISCONNECTING"
        case .reconnecting: phase = "DEGRADED"
        case .failed: phase = "FAILED"
        }
        vpn = VPN(phase: phase, backend: coordinator.lease == nil ? "UNKNOWN" : "ACTIVE",
                  tunnel: coordinator.localTunnelDown ? "DOWN" : (coordinator.state.protected ? "UP" : "UNKNOWN"),
                  session_id: Nullable(coordinator.lease?.id), failure_code: Nullable(phase == "FAILED" ? "CONNECTION_FAILED" : nil))
        logs = coordinator.journal
    }
}

struct PhoneJournal: Codable, Sendable {
    struct Event: Codable, Sendable {
        let at: String, elapsed_ms: Int, duration_ms: Int, attempt_id: UUID
        fileprivate let session_id: Nullable<UUID>
        let method: String, stage: String, outcome: String
        fileprivate let code: Nullable<String>, timeout_ms: Nullable<Int>, http_status_class: Nullable<Int>
        let consecutive_failures: Int
    }
    private(set) var events: [Event] = []
    private var last_failure = Nullable<Event>(nil)
    private(set) var dropped_events = 0

    mutating func record(_ stage: String, _ outcome: String, attempt: UUID, started: Date, method: String?,
                         session: UUID?, error: Error? = nil, timeout: Int? = nil) {
        let failure = error as? ClientError
        let code: String?
        switch failure?.code {
        case "TIMEOUT": code = "VPN_HTTPS_TIMEOUT"
        case "NETWORK_UNCERTAIN": code = "VPN_NETWORK_ERROR"
        case "EGRESS_MISMATCH": code = "VPN_EGRESS_MISMATCH"
        case "INTERNET_UNVERIFIED": code = "VPN_VERIFICATION_FAILED"
        case "TUNNEL_START_FAILED": code = "ENGINE_START_FAILED"
        case "CLEANUP_UNCONFIRMED": code = "CLEANUP_FAILED"
        case "UNSUPPORTED_CONFIGURATION": code = "VPN_INVALID_CONFIGURATION"
        default: code = error == nil ? nil : "UNKNOWN"
        }
        let now = Date()
        let elapsed = min(604800000, max(0, Int(now.timeIntervalSince(started) * 1000)))
        let previous = events.last { $0.attempt_id == attempt && $0.stage == stage && $0.outcome == "STARTED" }
        let status = failure?.status ?? 0
        let event = Event(at: ISO8601DateFormatter().string(from: now), elapsed_ms: elapsed,
                          duration_ms: outcome == "STARTED" ? 0 : max(0, elapsed - (previous?.elapsed_ms ?? 0)),
                          attempt_id: attempt, session_id: Nullable(session),
                          method: method.flatMap { Methods.all.contains($0) ? $0 : nil } ?? "unknown",
                          stage: stage, outcome: outcome, code: Nullable(code), timeout_ms: Nullable(timeout),
                          http_status_class: Nullable((100...599).contains(status) ? status / 100 : nil),
                          consecutive_failures: outcome == "FAILURE" ? min(100, (events.last?.consecutive_failures ?? 0) + 1) : 0)
        if events.count >= 100 { events.removeFirst(); dropped_events += 1 }
        events.append(event)
        if outcome == "FAILURE" { last_failure = Nullable(event) }
    }
}
