import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Production already has APIFailoverTransport. Keep testing on its own origin.
public struct PhoneAccountTransport: HTTPTransport {
    private let upstream: any HTTPTransport
    public init(upstream: any HTTPTransport) { self.upstream = upstream }

    public func send(_ original: URLRequest) async throws -> (Data, Int) {
        try Task.checkCancellation()
        guard let url = original.url, url.host == "api.test.prettylisavpn.com",
              original.httpMethod == "GET",
              ["/me", "/vpn/countries", "/vpn/sessions/current"].contains(url.path)
        else { return try await upstream.send(original) }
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
