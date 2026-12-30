import XCTest
@testable import PrettyLisaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor final class TestDriver: TunnelDriver {
    var status: DriverStatus = .down
    var leaseID: UUID?
    var onStatus: (() -> Void)?
    var starts = 0
    var stops = 0
    var traffic = true
    var reloadDelay: UInt64 = 0
    var deferStart = false
    func reload() async throws { if reloadDelay > 0 { try await Task.sleep(nanoseconds: reloadDelay) } }
    func start(_ payload: TunnelPayload) async throws { starts += 1; if !deferStart { status = .up }; leaseID = payload.leaseID }
    func stop() async throws { stops += 1; status = .down }
    func hasTraffic() async throws -> Bool { traffic }
}
actor VPNTransport: HTTPTransport {
    var creates = 0
    var attempts = 0
    var deletes = 0
    var closed = false
    var loseCreateResponse = false
    var loseDelete = false
    func loseDeleteResponse() { loseDelete = true }
    var wrongEgress = false
    var quotaUnavailable = false
    func loseResponse() { loseCreateResponse = true }
    func rejectEgress() { wrongEgress = true }
    func reserveQuotaElsewhere() { quotaUnavailable = true }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if request.url!.path.hasSuffix("/current") { return (creates > 0 && !closed ? try leaseData() : Data("null".utf8), 200) }
        if request.httpMethod == "POST" {
            attempts += 1
            if quotaUnavailable { return (Data(#"{"error":{"code":"FREE_QUOTA_RESERVED"}}"#.utf8), 409) }
            creates += 1
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            XCTAssertFalse(body.contains("private_key"))
            if loseCreateResponse { throw ClientError("TIMEOUT") }
            return (try leaseData(), 202)
        }
        if request.httpMethod == "DELETE" {
            deletes += 1; closed = true
            if loseDelete { throw ClientError("TIMEOUT") }
        }
        if request.url!.path.hasSuffix("/probe") {
            return (Data((wrongEgress ? #"{"verified":false,"ip":"1.2.3.4"}"# : #"{"verified":true,"ip":"8.8.4.4"}"#).utf8), 200)
        }
        if closed {
            var value = try JSONSerialization.jsonObject(with: leaseData()) as! [String: Any]
            value["status"] = "CLOSED"; value.removeValue(forKey: "configuration")
            return (try JSONSerialization.data(withJSONObject: value), 200)
        }
        return (try leaseData(), 200)
    }
}
final class VPNTests: XCTestCase {
    func testPhoneUplinkIgnoresRouteNotificationsAndRestartsOncePerHandover() {
        var path = PhoneUplink()
        XCTAssertEqual(path.update(available: true, interface: "en0"), .keep)
        XCTAssertEqual(path.update(available: true, interface: nil), .keep)
        XCTAssertEqual(path.update(available: true, interface: "en0"), .keep)
        XCTAssertEqual(path.update(available: true, interface: "pdp_ip0"), .restart)
        XCTAssertEqual(path.update(available: true, interface: "pdp_ip0"), .keep)
        XCTAssertEqual(path.update(available: false, interface: nil), .waitForNetwork)
        XCTAssertEqual(path.update(available: false, interface: nil), .keep)
        XCTAssertEqual(path.update(available: true, interface: "pdp_ip0"), .restart)
        XCTAssertEqual(path.update(available: true, interface: "pdp_ip0"), .keep)
    }

    func testPhonePageIgnoresLateAndSupersededResults() {
        var load = PhonePageLoad()
        XCTAssertTrue(load.waiting)
        let first = load.begin()
        let current = load.begin()
        XCTAssertFalse(load.finish(first))
        XCTAssertTrue(load.waiting)
        XCTAssertTrue(load.finish(current, failed: true))
        XCTAssertFalse(load.waiting)
        XCTAssertFalse(load.finish(current))
        XCTAssertTrue(load.failed)
        let retry = load.begin()
        XCTAssertTrue(load.finish(retry))
        XCTAssertFalse(load.failed)
    }

    @MainActor func testPhoneFallbackAndDiagnosticAttachment() async throws {
        let http = VPNTransport(), driver = TestDriver()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http),
                              store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.phoneVerification = true
        // Stub issues a WireGuard lease even for attempt one. Reject it, revoke, then retry.
        vpn.connect(country: "DE", methods: ["sstp", "wireguard"])
        for _ in 0..<200 {
            if !vpn.busy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vpn.state, .connected("wireguard"))
        XCTAssertEqual(vpn.previousMethod, "sstp")
        XCTAssertEqual(driver.starts, 1)
        let diagnostics = PhoneDiagnostics(version: "0.13.2", server: nil, language: "ru", plan: "FREE", coordinator: vpn)
        let report = SupportReport(id: UUID(), subject: "VPN", description: "Test", email: "owner@example.com", diagnostics: diagnostics)
        let restored = try WireJSON.decode(SupportReport.self, from: WireJSON.encode(report))
        XCTAssertEqual(restored.diagnostics?.preview, diagnostics.preview)
        let text = String(decoding: try restored.multipart(images: []).body, as: UTF8.self)
        XCTAssertTrue(text.contains("\"platform\":\"IOS\""))
        XCTAssertTrue(text.contains("\"backend_version\":null"))
        XCTAssertTrue(text.contains("\"stage\":\"VERIFY\""))
        XCTAssertTrue(text.contains("\"outcome\":\"FAILURE\""))
        XCTAssertFalse(text.contains("8.8.4.4"))
        XCTAssertFalse(text.contains(testKey))
        await http.loseDeleteResponse()
        await vpn.disconnect()
        XCTAssertEqual(vpn.state, .disconnected)
        let deletes = await http.deletes
        XCTAssertEqual(deletes, 2) // One per lease, including the rejected method.
        XCTAssertEqual(vpn.journal.events.last?.stage, "CLEANUP_REMOTE")
        XCTAssertEqual(vpn.journal.events.last?.outcome, "SUCCESS")
    }

    func testPhoneJournalIsBoundedAndRedactsUnknownErrors() throws {
        var journal = PhoneJournal()
        for _ in 0..<105 {
            journal.record("VERIFY", "FAILURE", attempt: UUID(), started: Date(), method: "private",
                           session: nil, error: ClientError("private"))
        }
        XCTAssertEqual(journal.events.count, 100)
        XCTAssertEqual(journal.dropped_events, 5)
        XCTAssertFalse(String(decoding: try WireJSON.encode(journal), as: UTF8.self).contains("private"))
    }

    @MainActor func testDisconnectDuringStartupStopsAndRevokesOnlyOnce() async throws {
        let http = VPNTransport(), driver = TestDriver()
        driver.deferStart = true
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http),
                              store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "DE", methods: ["wireguard"])
        for _ in 0..<100 {
            if driver.starts > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(driver.starts, 1)
        let before = driver.stops
        await vpn.disconnect()
        let deletes = await http.deletes
        XCTAssertEqual(deletes, 1)
        XCTAssertEqual(driver.stops, before + 1)
        XCTAssertEqual(vpn.state, .disconnected)
        XCTAssertFalse(vpn.busy)
    }

    @MainActor func testRestoredStopPrecedesNetworkAndHealthyTunnelIsPreserved() async throws {
        let http = VPNTransport(), driver = TestDriver()
        driver.status = .up
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http),
                              store: MemoryCredentials())
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        try await vpn.inspectPhoneTunnel(stopRequested: false)
        XCTAssertFalse(vpn.localTunnelDown)
        try await vpn.inspectPhoneTunnel(stopRequested: true)
        XCTAssertTrue(vpn.localTunnelDown)
        XCTAssertEqual(driver.stops, 1)
    }

    @MainActor func testOSStatusMayRemainDownAfterAcceptingStartRequest() async throws {
        let http = VPNTransport(), driver = TestDriver(); driver.deferStart = true
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "DE", methods: ["wireguard"])
        for _ in 0..<100 { if driver.starts == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(driver.starts, 1)
        XCTAssertEqual(vpn.state, .verifying)
        XCTAssertNil(vpn.verifiedIP)
        driver.status = .up
        for _ in 0..<200 { if vpn.state.protected { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vpn.state, .connected("wireguard"))
        XCTAssertEqual(driver.starts, 1)
        await vpn.disconnect()
        XCTAssertEqual(vpn.state, .disconnected)
    }
    @MainActor func testAccountWideQuotaRejectionDoesNotTryOtherMethods() async throws {
        let http = VPNTransport(), driver = TestDriver(); await http.reserveQuotaElsewhere()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "AUTO", methods: Methods.all)
        for _ in 0..<100 { if !vpn.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vpn.state, .failed("FREE_QUOTA_RESERVED"))
        let attempts = await http.attempts, creates = await http.creates
        XCTAssertEqual(attempts, 1); XCTAssertEqual(creates, 0)
        XCTAssertEqual(driver.starts, 0)
    }
    @MainActor func testDisconnectCancelsReconciliationAndBlocksConcurrentStart() async throws {
        let http = VPNTransport(), driver = TestDriver(); driver.reloadDelay = 1_000_000_000
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        let restore = Task { await vpn.reconcile() }
        for _ in 0..<100 { if vpn.busy { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        vpn.connect(country: "DE", methods: ["wireguard"])
        await vpn.disconnect(); await restore.value
        XCTAssertEqual(vpn.state, .disconnected)
        XCTAssertFalse(vpn.busy)
        XCTAssertEqual(driver.starts, 0)
        let creates = await http.creates
        XCTAssertEqual(creates, 0)
    }
    @MainActor func testLostCreateResponseDiscoversAndRemovesPeerBeforeFailing() async throws {
        let http = VPNTransport(), driver = TestDriver(); await http.loseResponse()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "DE", methods: ["wireguard"])
        for _ in 0..<100 { if !vpn.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vpn.state, .failed("TIMEOUT"))
        XCTAssertEqual(driver.starts, 0)
        let creates = await http.creates, deletes = await http.deletes
        XCTAssertEqual(creates, 1); XCTAssertEqual(deletes, 1)
    }
    @MainActor func testInterfaceUpWithWrongEgressNeverReportsConnected() async throws {
        let http = VPNTransport(), driver = TestDriver(); await http.rejectEgress()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "DE", methods: ["wireguard"])
        for _ in 0..<100 { if driver.status == .up { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(vpn.state.protected)
        XCTAssertNil(vpn.verifiedIP)
        await vpn.disconnect()
        XCTAssertEqual(vpn.state, .disconnected)
        let deletes = await http.deletes
        XCTAssertEqual(deletes, 1)
    }
    @MainActor func testVerifiedConnectionSerializesDuplicatesAndConfirmsCleanup() async throws {
        let http = VPNTransport(), driver = TestDriver()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "DE", methods: ["wireguard"])
        vpn.connect(country: "DE", methods: ["wireguard"])
        for _ in 0..<100 {
            if vpn.state.protected { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vpn.state, .connected("wireguard"))
        XCTAssertEqual(vpn.verifiedIP, "8.8.4.4")
        XCTAssertEqual(driver.starts, 1)
        let creates = await http.creates
        XCTAssertEqual(creates, 1)
        await vpn.disconnect()
        XCTAssertEqual(vpn.state, .disconnected)
        XCTAssertNil(vpn.verifiedIP)
        let deletes = await http.deletes
        XCTAssertEqual(deletes, 1)
    }
    @MainActor func testOSReassertionImmediatelyRemovesConnectedClaim() async throws {
        let http = VPNTransport(), driver = TestDriver()
        let session = Session(api: try API(base: URL(string: "https://api.example.com")!, transport: http), store: MemoryCredentials(Credentials(tokens: tokens())))
        let vpn = VPNCoordinator(session: session, driver: driver, keyPair: { (testKey, testKey) })
        vpn.connect(country: "AUTO", methods: ["wireguard"])
        for _ in 0..<100 {
            if vpn.state.protected { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        driver.status = .reasserting; driver.onStatus?()
        XCTAssertEqual(vpn.state, .reconnecting)
        XCTAssertFalse(vpn.state.protected)
        XCTAssertNil(vpn.verifiedIP)
        await vpn.disconnect()
    }
}
