import Foundation

public enum DriverStatus: String, Sendable { case down, starting, up, reasserting, stopping }
public enum ConnectionState: Equatable, Sendable {
    case disconnected, connecting(String), verifying, connected(String), reconnecting, disconnecting, failed(String)
    public var protected: Bool { if case .connected = self { return true }; return false }
}
@MainActor public protocol TunnelDriver: AnyObject {
    var status: DriverStatus { get }
    var leaseID: UUID? { get }
    var onStatus: (() -> Void)? { get set }
    func reload() async throws
    func start(_ payload: TunnelPayload) async throws
    func stop() async throws
    func hasTraffic() async throws -> Bool
}

@MainActor public final class VPNCoordinator {
    public private(set) var state: ConnectionState = .disconnected { didSet { onChange?() } }
    public private(set) var lease: Lease?
    public private(set) var verifiedIP: String?
    public var onChange: (() -> Void)?
    public var onAuthorizationLost: (() -> Void)?
    public var onLocalStop: (() -> Void)?
    public private(set) var previousMethod: String?
    public private(set) var currentMethod: String?
    private(set) var journal = PhoneJournal()
    private var journalKey: String?
    private var attemptID = UUID()
    private var started = Date()
    public var phoneVerification = false

    public func usePhoneJournal(owner: UUID?) {
        let key = owner.map { "vpn-events-v4:" + $0.uuidString }
        guard key != journalKey else { return }
        if let journalKey { UserDefaults.standard.removeObject(forKey: journalKey) }
        journalKey = key
        journal = key.flatMap { UserDefaults.standard.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode(PhoneJournal.self, from: $0) } ?? PhoneJournal()
    }

    private func log(_ stage: String, _ outcome: String, _ error: Error? = nil, timeout: Int? = nil) {
        guard phoneVerification else { return }
        journal.record(stage, outcome, attempt: attemptID, started: started, method: currentMethod ?? lease?.method,
                       session: lease?.id, error: error, timeout: timeout)
        if let journalKey, let data = try? WireJSON.encode(journal) {
            UserDefaults.standard.set(data, forKey: journalKey)
        }
    }

    public var disconnectPollWindow: TimeInterval = 35
    public func inspectPhoneTunnel(stopRequested: Bool) async throws {
        try await driver.reload()
        if stopRequested {
            try await driver.stop()
            onLocalStop?()
        }
        onChange?()
    }
    private let session: Session
    private let driver: any TunnelDriver
    private let keyPair: () -> (privateKey: String, publicKey: String)
    private var operation: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var checkID: UUID?
    private var stopping = false
    // A lost create response must still be reconciled before changing accounts.
    private var createUnconfirmed = false
    public var canForgetPhoneSession: Bool { !busy && localTunnelDown && lease == nil && !createUnconfirmed }
    private var idleOnPhone: Bool { localTunnelDown && lease == nil && !createUnconfirmed && driver.leaseID == nil }

    public var busy: Bool { operation != nil || stopping || checkTask != nil }
    public var localTunnelDown: Bool { driver.status == .down }
    public init(session: Session, driver: any TunnelDriver, keyPair: @escaping () -> (String, String)) {
        self.session = session; self.driver = driver; self.keyPair = keyPair
        driver.onStatus = { [weak self] in self?.statusChanged() }
    }
    private func row(_ suffix: String) async throws -> Lease? {
        try WireJSON.decode(Lease?.self, from: await session.request("vpn/sessions/" + suffix))
    }
    private func statusChanged() {
        guard !stopping, operation == nil else { return }
        switch driver.status {
        case .reasserting: state = .reconnecting; verifiedIP = nil
        case .down:
            if state.protected || state == .reconnecting || state == .verifying {
                state = .failed("TUNNEL_STOPPED"); verifiedIP = nil
            }
        case .up:
            if operation == nil { Task { await self.reconcile() } }
        default: break
        }
    }
    public func connect(country: String, methods: [String]) {
        connect(country: country, methods: methods, routing: RoutingPolicy())
    }
    public func connect(country: String, methods: [String], routing: RoutingPolicy) {
        guard !busy else { return }
        guard !methods.isEmpty, methods.allSatisfy(Methods.all.contains),
              country.range(of: "^(AUTO|[A-Z]{2})$", options: .regularExpression) != nil else {
            state = .failed("INVALID_SELECTION"); return
        }
        previousMethod = nil
        currentMethod = nil
        if phoneVerification { state = .connecting(methods[0]) }
        operation = Task {
            defer { operation = nil; onChange?() }
            do {
                try Task.checkCancellation()
                try await cleanup()
                var lastCode = "VPN_UNAVAILABLE"
                for method in methods {
                    try Task.checkCancellation()
                    previousMethod = currentMethod
                    currentMethod = method
                    attemptID = UUID(); started = Date()
                    log("CONNECTION", "STARTED")
                    state = .connecting(method)
                    do {
                        try await attempt(country: country, method: method, routing: routing)
                        return
                    } catch {
                        log("CONNECTION", Task.isCancelled ? "CANCELLED" : "FAILURE", error)
                        lastCode = (error as? ClientError)?.code ?? "CONNECTION_FAILED"
                        // Also discovers a peer whose POST response was lost; never allocate over an uncertain peer.
                        // Explicit disconnect owns cleanup once cancellation is requested.
                        try Task.checkCancellation()
                        try await cleanup()
                        try Task.checkCancellation()
                        if let failure = error as? ClientError,
                           failure.terminal || ["FREE_QUOTA_EXHAUSTED", "FREE_QUOTA_RESERVED", "VPN_CLEANUP_PENDING",
                                                "VPN_IDEMPOTENCY_CONFLICT", "VPN_KEY_IN_USE", "COUNTRY_UNAVAILABLE",
                                                "UNSUPPORTED_CONFIGURATION"].contains(failure.code) {
                            throw failure
                        }
                    }
                }
                throw ClientError(lastCode)
            } catch is CancellationError { }
            catch {
                if !stopping { state = .failed((error as? ClientError)?.code ?? "CONNECTION_FAILED") }
            }
        }
    }
    private func attempt(country: String, method: String, routing: RoutingPolicy) async throws {
        let keys = keyPair()
        log("ADMISSION", "STARTED")
        createUnconfirmed = true
        let data = try await session.request("vpn/sessions", method: "POST", body: WireJSON.encode([
            "country": country, "method": method, "public_key": keys.publicKey, "traffic_mode": routing.mode.rawValue
        ]), headers: ["Idempotency-Key": UUID().uuidString.lowercased()])
        lease = try WireJSON.decode(Lease.self, from: data)
        createUnconfirmed = false
        guard let identifier = lease?.id else { throw ClientError("INVALID_RESPONSE") }
        log("ADMISSION", "SUCCESS")
        log("PROVISIONING", "STARTED")
        let limit = Date().addingTimeInterval(65)
        while lease?.status == .PROVISIONING && Date() < limit {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            lease = try await row(identifier.uuidString.lowercased())
        }
        guard let ready = lease, ready.id == identifier, ready.method == method else { throw ClientError("VPN_SETUP_FAILED") }
        guard ready.status == .READY else { throw ClientError(ready.code ?? "VPN_SETUP_FAILED") }
        log("PROVISIONING", "SUCCESS")
        log("RUNTIME_START", "STARTED")
        let payload = try TunnelPayload.make(lease: ready, privateKey: keys.privateKey, apiBase: session.api.base, routing: routing)
        try Task.checkCancellation()
        try await driver.start(payload)
        try Task.checkCancellation()
        log("RUNTIME_START", "SUCCESS")
        if !phoneVerification { state = .verifying }
        let end = Date().addingTimeInterval(phoneVerification ? 20 : 35)
        var observedStart = false
        while Date() < end {
            try Task.checkCancellation()
            if driver.status != .down { observedStart = true }
            if driver.status == .up {
                if state != .verifying { state = .verifying }
                log("VERIFY", "STARTED", timeout: 4000)
                do {
                    try await verify(ready)
                    try Task.checkCancellation()
                    log("VERIFY", "SUCCESS")
                    log("CONNECTION", "SUCCESS")
                    state = .connected(method)
                    return
                } catch let error as ClientError where error.terminal { throw error }
                catch {
                    try Task.checkCancellation()
                    log("VERIFY", "FAILURE", error, timeout: 4000)
                }
            }
            // startTunnel() submits an asynchronous OS request. A still-disconnected
            // status before the first transition is not evidence that startup failed.
            if driver.status == .down && observedStart { throw ClientError("TUNNEL_START_FAILED") }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw ClientError("INTERNET_UNVERIFIED")
    }
    private func verify(_ row: Lease) async throws {
        guard row.deadline.map({ $0 > Date() }) == true, row.status == .READY,
              let expected = row.configuration?.expected_egress_ips,
              driver.status == .up, driver.leaseID == row.id else { throw ClientError("TUNNEL_UNAVAILABLE") }
        let data = try await session.request("vpn/sessions/\(row.id.uuidString.lowercased())/probe",
                                             query: [URLQueryItem(name: "nonce", value: UUID().uuidString)])
        let proof = try WireJSON.decode(Probe.self, from: data)
        guard proof.verified, expected.contains(proof.ip), try await driver.hasTraffic(),
              driver.status == .up else { throw ClientError("EGRESS_MISMATCH") }
        verifiedIP = proof.ip
    }
    public func reconcile(skipIdlePhone: Bool = false) async {
        guard !busy else { return }
        let id = UUID()
        let task = Task { await self.reconcileState(skipIdlePhone: skipIdlePhone) }
        checkTask = task; checkID = id
        await task.value
        if checkID == id {
            checkTask = nil; checkID = nil
            if skipIdlePhone { onChange?() }
        }
    }
    private func reconcileState(skipIdlePhone: Bool) async {
        do {
            try await driver.reload()
            try Task.checkCancellation()
            if skipIdlePhone && idleOnPhone { return }
            lease = try await row("current")
            createUnconfirmed = false
            try Task.checkCancellation()
            guard let current = lease else {
                if driver.status != .down { try await driver.stop() }
                state = .disconnected; verifiedIP = nil; return
            }
            guard current.id == driver.leaseID, driver.status != .down,
                  current.status == .READY, current.deadline.map({ $0 > Date() }) == true else {
                try await cleanup(); state = .disconnected; return
            }
            if driver.status == .reasserting { state = .reconnecting; return }
            if !phoneVerification || !state.protected { state = .verifying }
            try await verify(current)
            try Task.checkCancellation()
            state = .connected(current.method)
        } catch is CancellationError { return
        } catch let error as ClientError where error.terminal || error.status == 403 {
            // An ambiguous refresh is not proof of server revocation. Keep OS tunnel visible, ask for OTP.
            if error.code != "ROTATION_UNCERTAIN" { try? await driver.stop() }
            state = .failed(error.code); verifiedIP = nil; onAuthorizationLost?()
        } catch {
            if driver.status != .down { state = .reconnecting } else { state = .failed((error as? ClientError)?.code ?? "NETWORK_UNCERTAIN") }
            verifiedIP = nil
        }
    }
    public func disconnect() async { await stop(accountChange: false) }

    public func resetPhoneAccount() {
        guard localTunnelDown, !busy else { return }
        lease = nil
        previousMethod = nil; currentMethod = nil
        verifiedIP = nil
        createUnconfirmed = false
        if state != .disconnected { state = .disconnected }
    }

    public func prepareAccountChange() async { await stop(accountChange: true) }

    private func stop(accountChange: Bool) async {
        guard !stopping else { return }
        stopping = true
        state = .disconnecting
        operation?.cancel()
        checkTask?.cancel()
        await checkTask?.value
        checkTask = nil; checkID = nil
        await operation?.value
        operation = nil
        do {
            try await cleanup(accountChange: accountChange)
            state = .disconnected
        } catch { state = .failed((error as? ClientError)?.code ?? "CLEANUP_UNCONFIRMED") }
        stopping = false
        onChange?()
    }
    private func cleanup(accountChange: Bool = false) async throws {
        verifiedIP = nil
        let wasDown = localTunnelDown
        log("CLEANUP_LOCAL", "STARTED")
        do {
            try await driver.stop()
            log("CLEANUP_LOCAL", "SUCCESS")
        } catch {
            log("CLEANUP_LOCAL", "FAILURE", error)
            throw error
        }
        if !wasDown || accountChange || stopping { onLocalStop?() }
        try Task.checkCancellation()
        // A phone with no VPN profile, operation or lease has nothing to revoke.
        // In particular, do not request an authenticated row before first login.
        if accountChange, wasDown, idleOnPhone { return }
        if accountChange, localTunnelDown, !(try await session.hasCredentials()) { return }
        log("CLEANUP_REMOTE", "STARTED")
        do {
            try await cleanupRemote()
            log("CLEANUP_REMOTE", "SUCCESS")
        } catch {
            log("CLEANUP_REMOTE", Task.isCancelled ? "CANCELLED" : "FAILURE", error)
            throw error
        }
    }
    private func cleanupRemote() async throws {
        var current = lease
        if current == nil { current = try await row("current") }
        if current == nil && createUnconfirmed && (stopping || phoneVerification) {
            // The server may still be committing the canceled create request.
            try await Task.sleep(nanoseconds: 750_000_000)
            current = try await row("current")
        }
        createUnconfirmed = false
        guard let current else { return }
        let path = current.id.uuidString.lowercased()
        if current.status != .CLOSED {
            // Keep a newly discovered lease until cleanup is confirmed, even if DELETE times out.
            lease = current
            if current.status != .REVOKING {
                do {
                    let response = try await session.request("vpn/sessions/" + path, method: "DELETE")
                    if let closed = try? WireJSON.decode(Lease.self, from: response),
                       closed.id == current.id, closed.status == .CLOSED { lease = nil; return }
                } catch let error as ClientError where phoneVerification && error.isTransportFailure {
                    // A missing response does not imply failure. Confirm via GET below, never replay DELETE.
                    try Task.checkCancellation()
                }
            }
            let limit = Date().addingTimeInterval(stopping ? disconnectPollWindow : 35)
            while Date() < limit {
                try Task.checkCancellation()
                if let observed = try await row(path), observed.id == current.id {
                    if observed.status == .CLOSED { lease = nil; return }
                    lease = observed
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            throw ClientError("CLEANUP_UNCONFIRMED")
        }
        lease = nil
    }
}
