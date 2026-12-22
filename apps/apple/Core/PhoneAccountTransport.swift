import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reuse the successful login connection for account reads on the same route.
/// Session setup reuses the control connection. Proofs must use a fresh route.
private func leaseRead(_ path: String) -> Bool {
    guard path.hasPrefix("/vpn/sessions/") else { return false }
    let id = String(path.dropFirst("/vpn/sessions/".count))
    return id == "current" || UUID(uuidString: id) != nil
}

public final class PhoneAccountPool: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private final class Connection: @unchecked Sendable {
        let session = SecureHTTPTransport.makeSession(delegate: SecureHTTPTransport())
        deinit { session.finishTasksAndInvalidate() }

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            try await SecureHTTPTransport.execute(request, in: session)
        }
    }
    private var pool: Connection?
    private let direct = SecureHTTPTransport()

    private func connection() -> Connection {
        lock.lock(); defer { lock.unlock() }
        if let pool { return pool }
        let session = Connection()
        pool = session
        return session
    }

    public init() {}
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        pool = nil
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard let url = request.url, url.host == "api.test.prettylisavpn.com",
              leaseRead(url.path) || url.path == "/vpn/sessions" ||
              ["/auth/request-otp", "/auth/verify-otp", "/auth/refresh", "/auth/logout",
               "/me", "/vpn/countries", "/billing/overview", "/devices", "/vpn/traffic/services", "/messages", "/devices/preferences/sync"].contains(url.path)
        else { return try await direct.send(request) }
        var bounded = request
        if ["/messages", "/devices/preferences/sync", "/auth/logout"].contains(url.path) {
            bounded.timeoutInterval = min(request.timeoutInterval, 7)
        }
        do { return try await connection().send(bounded) }
        catch { reset(); throw error }
    }
}

/// Production already has APIFailoverTransport. Keep testing on its own origin.
public struct PhoneAccountTransport: HTTPTransport {
    private let upstream: any HTTPTransport
    public init(upstream: any HTTPTransport) { self.upstream = upstream }

    public func send(_ original: URLRequest) async throws -> (Data, Int) {
        try Task.checkCancellation()
        if original.httpMethod == "GET", let path = original.url?.path,
           path.hasPrefix("/vpn/sessions/"), path.hasSuffix("/probe") {
            var probe = original
            probe.timeoutInterval = min(original.timeoutInterval, 4)
            return try await upstream.send(probe)
        }
        guard let url = original.url, url.host == "api.test.prettylisavpn.com",
              APIFailoverTransport.replayable(original)
        else { return try await upstream.send(original) }
        let read = original.httpMethod == "GET" && (leaseRead(url.path) || ["/me", "/vpn/countries"].contains(url.path))
        // Reuse the exact body, public key and UUID. Never retry an unkeyed write.
        let create = original.httpMethod == "POST" && url.path == "/vpn/sessions" && original.httpBody != nil
        guard read || create else { return try await upstream.send(original) }
        var request = original
        request.timeoutInterval = min(original.timeoutInterval, 7)
        do {
            return try await upstream.send(request)
        } catch let failure as ClientError where failure.isTransportFailure {
            try await Task.sleep(nanoseconds: 300_000_000)
            return try await upstream.send(request)
        }
    }
}

extension ClientError {
    public var isTransportFailure: Bool {
        status == 0 && (code == "NETWORK_UNCERTAIN" || code == "TIMEOUT")
    }
}
