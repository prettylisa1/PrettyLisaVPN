import XCTest
@testable import PrettyLisaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor AccountStub: HTTPTransport {
    var paths: [String] = []
    let rejection: String?
    init(_ rejection: String? = nil) { self.rejection = rejection }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        paths.append(request.url!.path)
        if paths.count == 1 { throw ClientError("TIMEOUT") }
        if let rejection {
            return (Data(#"{"error":{"code":"\#(rejection)"}}"#.utf8), 401)
        }
        return (Data("{}".utf8), 200)
    }
}

final class PhoneAccountTests: XCTestCase {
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
                               ("DELETE", "vpn/sessions/current"), ("GET", "messages")] {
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
