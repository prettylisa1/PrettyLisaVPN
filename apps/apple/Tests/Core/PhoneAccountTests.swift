import XCTest
@testable import PrettyLisaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct PhoneProbeStub: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if request.url?.path.hasSuffix("/probe") == true {
            XCTAssertEqual(request.timeoutInterval, 4)
            return (Data(), 200)
        }
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.timeoutInterval, 5)
        if request.url?.host == "ipwho.is" { return (Data(), 503) }
        return (Data(#"{"ip":"192.0.2.1","country":"DE","city":"Berlin"}"#.utf8), 200)
    }
}

final class PhoneNetworkTests: XCTestCase {
    func testPhoneBudgetsAndPublicRegionFallback() async throws {
        let transport = PhoneAccountTransport(upstream: PhoneProbeStub())
        _ = try await transport.send(URLRequest(url: URL(string: "https://example.com/vpn/sessions/id/probe")!))
        let region = await PhoneRegion.lookup(using: transport)
        XCTAssertEqual(region?.country, "DE")
        XCTAssertEqual(region?.city, "Berlin")
        XCTAssertEqual(region?.ip, "192.0.2.1")
    }
}

private actor AccountStub: HTTPTransport {
    var paths: [String] = []
    var requests: [URLRequest] = []
    let rejection: String?
    init(_ rejection: String? = nil) { self.rejection = rejection }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        paths.append(request.url!.path)
        if paths.count == 1 { throw ClientError("TIMEOUT") }
        if let rejection {
            return (Data(#"{"error":{"code":"\#(rejection)"}}"#.utf8), 401)
        }
        return (Data("{}".utf8), 200)
    }
}

private actor PhoneServer: HTTPTransport {
    var paths: [String] = []
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let path = request.url!.path
        paths.append(path)
        switch path {
        case "/vpn/countries":
            return (Data(#"{"autopilot":{"available":true,"quality":99},"countries":[{"country_code":"DE","quality":92,"available":true}]}"#.utf8), 200)
        case "/auth/logout": return (Data(), 204)
        default: throw ClientError("TIMEOUT")
        }
    }
}

final class PhoneAccountTests: XCTestCase {
    @MainActor func testIdlePhoneDoesNotRequireCurrentVPNForLoginLocationsOrLogout() async throws {
        let server = PhoneServer()
        let api = try API(base: URL(string: "https://api.test.prettylisavpn.com")!,
                          transport: PhoneAccountTransport(upstream: server))
        let vault = MemoryCredentials()
        let session = Session(api: api, store: vault)
        let driver = TestDriver()
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { ("", "") })
        await vpn.prepareAccountChange()
        XCTAssertEqual(vpn.state, .disconnected)
        try vault.write(Credentials(tokens: tokens()))
        await vpn.reconcile(skipIdlePhone: true)
        let locations = try WireJSON.decode(Countries.self, from: await session.request("vpn/countries"))
        XCTAssertEqual(locations.countries.first?.country_code, "DE")
        await vpn.prepareAccountChange()
        XCTAssertEqual(vpn.state, .disconnected)
        try await session.logout(verifyLostResponse: true)
        XCTAssertNil(try vault.read())
        let paths = await server.paths
        XCTAssertEqual(paths, ["/vpn/countries", "/auth/logout"])
    }

    @MainActor func testExistingTunnelRequiresCleanupAndStaleErrorCanBeReset() async throws {
        let server = PhoneServer()
        let vault = MemoryCredentials(Credentials(tokens: tokens()))
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: server), store: vault)
        let driver = TestDriver()
        driver.status = .up
        driver.leaseID = UUID()
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { ("", "") })
        await vpn.prepareAccountChange()
        XCTAssertTrue(vpn.localTunnelDown)
        XCTAssertEqual(vpn.state, .failed("TIMEOUT"))
        let paths = await server.paths
        XCTAssertEqual(paths, ["/vpn/sessions/current"])
        XCTAssertNotNil(try vault.read())
        try await session.forget()
        vpn.resetPhoneAccount()
        XCTAssertEqual(vpn.state, .disconnected)
    }

    func testResendRoundsUpAndExpiresInBackground() {
        let start = ContinuousClock().now
        let resend = PhoneResend(sentAt: start)
        XCTAssertEqual(resend.remaining(at: start), 60)
        XCTAssertEqual(resend.remaining(at: start.advanced(by: .milliseconds(59999))), 1)
        XCTAssertEqual(resend.remaining(at: start.advanced(by: .seconds(60))), 0)
        XCTAssertEqual(resend.remaining(at: start.advanced(by: .seconds(300))), 0)
    }

    func testPlanLabels() {
        XCTAssertEqual(PhonePlan.label("FREE"), "FREE 🕊️")
        XCTAssertEqual(PhonePlan.label("PREMIUM"), "PREMIUM ⭐")
        XCTAssertEqual(PhonePlan.label("PLATINUM"), "PLATINUM 💎")
    }

    func testPhoneAdmissionRetryKeepsIdentityAndBody() async throws {
        let stub = AccountStub()
        let api = try API(base: URL(string: "https://api.test.prettylisavpn.com")!,
                          transport: PhoneAccountTransport(upstream: stub))
        let key = UUID().uuidString
        let body = Data("{}".utf8)
        _ = try await api.data("vpn/sessions", method: "POST", body: body, headers: ["Idempotency-Key": key])
        let copies = await stub.requests
        XCTAssertEqual(copies.count, 2)
        for copy in copies {
            XCTAssertEqual(copy.httpBody, body)
            XCTAssertEqual(copy.value(forHTTPHeaderField: "Idempotency-Key"), key)
            XCTAssertEqual(copy.timeoutInterval, 7)
        }
    }

    func testReadRetryIsScoped() async throws {
        for path in ["me", "vpn/countries", "vpn/sessions/current"] {
            let stub = AccountStub()
            let api = try API(base: URL(string: "https://api.test.prettylisavpn.com")!,
                              transport: PhoneAccountTransport(upstream: stub))
            _ = try await api.data(path)
            let paths = await stub.paths
            XCTAssertEqual(paths, ["/" + path, "/" + path])
        }
        XCTAssertFalse(ClientError("TIMEOUT", status: 503).isTransportFailure)
        for (method, path) in [("POST", "auth/logout"), ("POST", "auth/request-otp"),
                               ("POST", "vpn/sessions"), ("DELETE", "vpn/sessions/current"), ("GET", "messages")] {
            let stub = AccountStub()
            let api = try API(base: URL(string: "https://api.test.prettylisavpn.com")!,
                              transport: PhoneAccountTransport(upstream: stub))
            do { _ = try await api.data(path, method: method); XCTFail() }
            catch { XCTAssertEqual(error as? ClientError, ClientError("TIMEOUT")) }
            let paths = await stub.paths
            XCTAssertEqual(paths, ["/" + path])
        }
    }

    func testLostLogoutResponseNeedsConfirmedRevocation() async throws {
        for rejection in [nil, "invalid_session", "invalid_access_token"] {
            let stub = AccountStub(rejection)
            let vault = MemoryCredentials(Credentials(tokens: tokens()))
            let api = try API(base: URL(string: "https://api.example.com")!, transport: stub)
            let session = Session(api: api, store: vault)
            do {
                try await session.logout(verifyLostResponse: true)
                XCTAssertEqual(rejection, "invalid_session")
            } catch {
                XCTAssertNotEqual(rejection, "invalid_session")
                XCTAssertEqual(error as? ClientError, ClientError("TIMEOUT"))
            }
            let paths = await stub.paths
            XCTAssertEqual(paths, ["/auth/logout", "/me"])
            XCTAssertEqual(try vault.read() == nil, rejection == "invalid_session")
        }
    }
}
