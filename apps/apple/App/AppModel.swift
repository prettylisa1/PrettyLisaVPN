import SwiftUI
import CryptoKit
import PrettyLisaCore

@MainActor final class AppModel: ObservableObject {
    enum Page: String, CaseIterable, Identifiable {
        case home, subscription, devices, messages, support, settings, about
        var id: String { rawValue }
        var key: String { ["home": "home", "subscription": "ui_subscription", "devices": "ui_devices", "messages": "ui_account_messages", "support": "ui_help_and_support", "settings": "settings", "about": "about"][rawValue]! }
        var icon: String { ["home": "shield.lefthalf.filled", "subscription": "creditcard", "devices": "desktopcomputer.and.iphone", "messages": "envelope", "support": "questionmark.bubble", "settings": "gearshape", "about": "info.circle"][rawValue]! }
    }
    @Published var page: Page = .home {
        didSet {
            #if os(iOS)
            if oldValue != page {
                pageRequest?.cancel()
                pageLoad = PhonePageLoad()
            }
            #endif
        }
    }
    #if os(iOS)
    @Published private(set) var pageLoad = PhonePageLoad()
    private var pageRequest: Task<Void, Never>?
    var waitingForPage: Bool { !fixtures && pageLoad.waiting }

    private func loadPhonePage(_ target: Page) async {
        pageRequest?.cancel()
        let id = pageLoad.begin()
        let epoch = messageEpoch
        let request = Task {
            do {
                try Task.checkCancellation()
                if target == .devices {
                    try await activateDevice()
                    try Task.checkCancellation()
                    let value = try WireJSON.decode([Device].self, from: await session.request("devices"))
                    guard epoch == messageEpoch, !Task.isCancelled, pageLoad.finish(id) else { return }
                    devices = value
                } else {
                    let value = try WireJSON.decode(BillingOverview.self, from: await session.request("billing/overview"))
                    try value.validate()
                    guard epoch == messageEpoch, !Task.isCancelled, pageLoad.finish(id) else { return }
                    billing = value
                }
            } catch {
                guard epoch == messageEpoch, !Task.isCancelled else { return }
                guard pageLoad.finish(id, failed: true) else { return }
                if (error as? ClientError)?.terminal == true { handle(error) }
            }
        }
        pageRequest = request
        let timer = Task {
            try await Task.sleep(nanoseconds: 10_000_000_000)
            if pageLoad.finish(id, failed: true) { request.cancel() }
        }
        await request.value
        timer.cancel()
    }
    #endif
    @Published var profile: Profile?
    @Published var countries: Countries?
    @Published var devices: [Device] = []
    @Published var messages: [AccountMessage] = []
    @Published var messageVisit = MessageVisit()
    @Published var messageError = false
    @Published var messageBusy = false
    @Published var messageNow = Date()
    private var messagesLoaded = false
    private var messagesLoading = false
    private var messageEpoch = 0
    private var messageAttempt = Date.distantPast
    var popupMessage: AccountMessage? {
        guard profile != nil, !needsSignIn, !deviceLimited else { return nil }
        return messageVisit.next(messages, now: messageNow)
    }
    @Published var billing: BillingOverview?
    @Published var backendVersion: String?
    @Published var error: String?
    @Published var busy = false
    @Published var otpSent = false
    #if os(iOS)
    @Published private(set) var restoring = true
    @Published private(set) var signingOut = false
    private let accountPool = PhoneAccountPool()
    private var lastTunnelDown = true
    @Published private(set) var stopPending = UserDefaults.standard.bool(forKey: "vpn:stopPending") {
        didSet { UserDefaults.standard.set(stopPending, forKey: "vpn:stopPending") }
    }
    @Published private(set) var resend: PhoneResend?
    @Published var logoutRecovery = false
    @Published var homeUnavailable = false
    #endif
    @Published var needsSignIn = false
    @Published private(set) var hasLocalSession = false
    @Published var country = "AUTO"
    @Published var methods = Methods.all
    @Published private(set) var traffic: TrafficSelection = {
        guard let data = UserDefaults.standard.data(forKey: "traffic:v1"),
              let saved = try? JSONDecoder().decode(TrafficSelection.self, from: data),
              (try? saved.policy()) != nil else { return TrafficSelection() }
        return saved
    }()
    @Published var supportReceipt: SupportReceipt?
    @Published var supportFrozen = false
    #if DEBUG && targetEnvironment(simulator)
    let simulator = SimulatorVPNController()
    #endif
    let session: Session
    let vpn: VPNCoordinator
    let vault: KeychainStore
    let websiteOrigin: String
    let platform: String
    let version: String
    let simulation: Bool
    let fixtures: Bool
    private var supportRequest: SupportReport?
    private var supportImages: [SupportImage] = []

    init() throws {
        guard let address = Bundle.main.object(forInfoDictionaryKey: "APIBaseURL") as? String,
              let url = URL(string: address) else { throw ClientError("INVALID_API_URL") }
        websiteOrigin = url.host == "api.test.prettylisavpn.com" ? "https://test.prettylisavpn.com" : "https://prettylisavpn.com"
        #if os(iOS)
        let api = try API(base: url, transport: PhoneAccountTransport(upstream: accountPool))
        #else
        let api = try API(base: url)
        #endif
        #if targetEnvironment(simulator)
        vault = KeychainStore(group: nil)
        #else
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedKeychainGroup") as? String,
              !group.contains("$("), !group.isEmpty else { throw ClientError("SIGNING_REQUIRED") }
        #if os(iOS)
        vault = KeychainStore(group: PhoneKeychain.accessGroup(group, bundleID: Bundle.main.bundleIdentifier))
        #else
        vault = KeychainStore(group: group)
        #endif
        #endif
        #if os(iOS)
        platform = "IOS"
        #else
        platform = "MACOS"
        #endif
        version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        session = Session(api: api, store: vault)
        let driver = NetworkTunnelDriver(store: vault, extensionID: (Bundle.main.bundleIdentifier ?? "") + ".tunnel")
        vpn = VPNCoordinator(session: session, driver: driver) {
            let key = Curve25519.KeyAgreement.PrivateKey()
            return (key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
        }
        #if DEBUG
        fixtures = ProcessInfo.processInfo.arguments.contains("-ui-fixtures")
        #if targetEnvironment(simulator)
        simulation = ProcessInfo.processInfo.arguments.contains("-simulate-vpn")
        #else
        simulation = false
        #endif
        #else
        fixtures = false; simulation = false
        #endif
        if let saved = UserDefaults.standard.stringArray(forKey: "methods"), !saved.isEmpty, saved.allSatisfy(Methods.all.contains) { methods = saved }
        #if os(iOS)
        vpn.phoneVerification = true
        vpn.disconnectPollWindow = 6
        vpn.onLocalStop = { [weak self] in self?.accountPool.reset() }
        #endif
        vpn.onChange = { [weak self] in
            #if os(iOS)
            if let self, self.lastTunnelDown != self.vpn.localTunnelDown {
                self.lastTunnelDown = self.vpn.localTunnelDown
                self.accountPool.reset()
            }
            #endif
            self?.objectWillChange.send()
        }
        vpn.onAuthorizationLost = { [weak self] in self?.error = "REAUTH_REQUIRED"; self?.needsSignIn = true }
        #if DEBUG && targetEnvironment(simulator)
        simulator.onChange = { [weak self] in self?.objectWillChange.send() }
        if ProcessInfo.processInfo.arguments.contains("-verify-keychain") {
            try verifySimulatorKeychain(vault)
        }
        #endif
    }
    var controller: any VPNControlling {
        #if DEBUG && targetEnvironment(simulator)
        if simulation { return simulator }
        #endif
        return vpn
    }
    var connection: ConnectionState { controller.state }
    var deviceLimited: Bool { profile?.deviceLimited == true }
    func reconcileIfAllowed() async {
        guard profile != nil, !deviceLimited, !Task.isCancelled else { return }
        #if os(iOS)
        guard !signingOut, !needsSignIn else { return }
        if stopPending {
            if !vpn.busy { await disconnect() }
        } else {
            await vpn.reconcile(skipIdlePhone: true)
        }
        #else
        await vpn.reconcile()
        #endif
    }
    func perform(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await action() }
            catch { self.handle(error) }
        }
    }
    private func handle(_ failure: Error) {
        guard !(failure is CancellationError) else { return }
        let value = failure as? ClientError
        error = value?.code ?? "NETWORK_UNCERTAIN"
        if value?.terminal == true || value?.status == 401 { needsSignIn = true }
    }
    func restore() async {
        #if os(iOS)
        defer { restoring = false }
        #endif
        #if DEBUG
        if fixtures {
            do {
                profile = try fixture(ProcessInfo.processInfo.arguments.contains("-device-limit-fixture") ? "profile-pending" : "profile", Profile.self)
                countries = try fixture("countries", Countries.self)
                devices = try fixture(deviceLimited ? "devices-pending" : "devices", [Device].self)
                let billingFixture = ProcessInfo.processInfo.arguments.contains("-subscription-canceled-fixture") ? "billing-canceled" : (ProcessInfo.processInfo.arguments.contains("-subscription-paid-fixture") ? "billing-paid" : "billing")
                billing = try fixture(ProcessInfo.processInfo.arguments.contains("-subscription-packages-fixture") ? "billing-packages" : billingFixture, BillingOverview.self)
                if ProcessInfo.processInfo.arguments.contains("-message-fixture") {
                    let inbox = try fixture("messages", Messages.self)
                    try inbox.validate()
                    let mode: MessageDismissalMode = ProcessInfo.processInfo.arguments.contains("-mandatory-message") ? .requireLink : (ProcessInfo.processInfo.arguments.contains("-repeat-message") ? .nextVisit : .once)
                    messages = inbox.messages.filter { $0.dismissal_mode == mode }
                }
            } catch { self.error = "INVALID_FIXTURE" }
            return
        }
        #endif
        do {
            #if os(iOS)
            hasLocalSession = try await session.hasCredentials()
            #if !targetEnvironment(simulator)
            try await vpn.inspectPhoneTunnel(stopRequested: stopPending)
            #endif
            Task { await loadVersion() }
            if hasLocalSession {
                try await refresh()
                Task { await reconcileIfAllowed() }
            }
            #else
            await loadVersion()
            hasLocalSession = try await session.hasCredentials()
            if hasLocalSession { try await refresh(); await reconcileIfAllowed() }
            #endif
        } catch { handle(error) }
    }
    private func loadVersion() async {
        backendVersion = try? WireJSON.decode(BackendVersion.self, from: await session.api.data("version")).application_version
    }
    func requestOTP(_ email: String) {
        #if os(iOS)
        guard !otpSent || (resend?.remaining() ?? 0) == 0 else { return }
        #endif
        perform {
            try await self.session.requestOTP(email: email.trimmingCharacters(in: .whitespacesAndNewlines))
            #if os(iOS)
            self.resend = PhoneResend()
            #endif
            self.otpSent = true
        }
    }
    func login(email: String, code: String) {
        perform {
            // Stop the previous identity's tunnel before replacing credentials. A revoked/expired
            // session may prevent remote cleanup, but cannot justify keeping its local tunnel up.
            #if os(iOS)
            await self.vpn.prepareAccountChange()
            #else
            await self.vpn.disconnect()
            #endif
            guard self.vpn.localTunnelDown else { throw ClientError("TUNNEL_STOP_FAILED") }
            try await self.session.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines), code: code,
                                         installation: self.vault.installationID(), platform: self.platform, name: "PrettyLisaVPN " + self.platform)
            self.resetAccount()
            self.hasLocalSession = true
            try await self.refresh()
            #if os(iOS)
            Task { await self.reconcileIfAllowed() }
            #else
            await self.reconcileIfAllowed()
            #endif
        }
    }
    func refresh() async throws {
        if fixtures { return }
        let epoch = messageEpoch
        let current = try WireJSON.decode(Profile.self, from: await session.request("me"))
        try Task.checkCancellation()
        guard epoch == messageEpoch else { throw CancellationError() }
        guard ["FREE", "PREMIUM", "PLATINUM"].contains(current.plan), (0...5).contains(current.active_device_count) else { throw ClientError("INVALID_RESPONSE") }
        #if os(iOS)
        // Publish the profile after locations so optional inbox and preference
        // requests cannot take the session gate ahead of the country picker.
        guard !signingOut else { throw CancellationError() }
        if profile?.id != current.id {
            vpn.usePhoneJournal(owner: current.id)
            traffic = try PhoneTrafficStore(owner: current.id).load(restoring: restoring)
        }
        #else
        profile = current
        #endif
        if current.deviceLimited { profile = current; countries = nil; messages = []; billing = nil; return }
        do {
            let loaded = try WireJSON.decode(Countries.self, from: await session.request("vpn/countries"))
            try Task.checkCancellation()
            guard epoch == messageEpoch else { throw CancellationError() }
            countries = loaded
            #if os(iOS)
            homeUnavailable = false
            profile = current
            #endif
        } catch let failure as ClientError where failure.isTransportFailure {
            #if os(iOS)
            guard !Task.isCancelled, epoch == messageEpoch else { throw CancellationError() }
            homeUnavailable = !vpn.busy && vpn.localTunnelDown
            profile = current
            #else
            throw failure
            #endif
        }
    }
    func loadMessages() async {
        #if os(iOS)
        guard !signingOut, !vpn.busy else { return }
        #endif
        messageNow = Date()
        guard profile != nil, !needsSignIn, !deviceLimited, !fixtures, !messagesLoading,
              !messagesLoaded || popupMessage?.requiresLink == true,
              Date().timeIntervalSince(messageAttempt) >= 10 else { return }
        messagesLoading = true; messageAttempt = Date()
        let epoch = messageEpoch
        defer { if epoch == messageEpoch { messagesLoading = false } }
        var context = [URLQueryItem(name: "platform", value: platform), .init(name: "app_version", value: version),
                       .init(name: "locale", value: Locale.current.identifier.replacingOccurrences(of: "_", with: "-")), .init(name: "schema_version", value: "2")]
        do {
            let data: Data
            do { data = try await session.request("messages", query: context) }
            catch let failure as ClientError where failure.status == 422 {
                context[3] = .init(name: "schema_version", value: "1")
                data = try await session.request("messages", query: context)
            }
            let inbox = try WireJSON.decode(Messages.self, from: data); try inbox.validate()
            guard epoch == messageEpoch, !Task.isCancelled else { return }
            messages = inbox.messages.filter { $0.fresh() }; messagesLoaded = true
        } catch {
            // Optional delivery never breaks profile/login; retain a known mandatory popup on outages.
        }
    }
    func deferMessage(_ message: AccountMessage) {
        guard !deviceLimited, !messageBusy, messageVisit.canClose(message), message.dismissal_mode != .once else { return }
        messageVisit.deferMessage(message); messageError = false
    }
    func closeMessage(_ message: AccountMessage) {
        guard messageVisit.canClose(message) else { return }
        if message.dismissal_mode == .once { acknowledge(message) } else { deferMessage(message) }
    }
    func loadPage() async {
        guard profile != nil, !fixtures, !Task.isCancelled else { return }
        let epoch = messageEpoch
        if deviceLimited && ![.home, .devices, .settings].contains(page) { page = .home; return }
        #if os(iOS)
        if page == .devices || page == .subscription {
            await loadPhonePage(page)
            return
        }
        #endif
        do {
            switch page {
            case .devices:
                try await activateDevice()
                let loaded = try WireJSON.decode([Device].self, from: await session.request("devices"))
                guard epoch == messageEpoch, !Task.isCancelled else { return }
                devices = loaded
            case .subscription:
                let value = try WireJSON.decode(BillingOverview.self, from: await session.request("billing/overview"))
                try value.validate()
                guard epoch == messageEpoch, !Task.isCancelled else { return }
                billing = value
            case .home:
                #if os(iOS)
                guard !vpn.busy else { return }
                #endif
                try await refresh()
                await reconcileIfAllowed()
            default: break
            }
        } catch {
            guard epoch == messageEpoch, !Task.isCancelled else { return }
            #if os(iOS)
            if page == .home, (error as? ClientError)?.isTransportFailure == true {
                guard !vpn.busy, vpn.localTunnelDown else { return }
                homeUnavailable = true
                return
            }
            #endif
            handle(error)
        }
    }
    private func activateDevice() async throws {
        guard deviceLimited else { return }
        do {
            let device = try WireJSON.decode(Device.self, from: await session.request("devices/activate", method: "POST", body: Data("{}".utf8)))
            guard device.status == "ACTIVE", device.is_current else { throw ClientError("INVALID_RESPONSE") }
        } catch let failure as ClientError where failure.code == "device_limit_reached" { }
        try await refresh()
    }
    #if os(iOS)
    struct CodeReply: Decodable {
        let kind: String
        let months: Int?
        let paid_until: String?
    }
    func applyCode(_ code: String, redeem: Bool, open: @escaping (URL) -> Void, result: @escaping (CodeReply?) -> Void) {
        guard !deviceLimited, !fixtures, let owner = profile?.id else { return }
        perform {
            do {
                let body = ["code": code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), "language": CheckoutContext.current.language]
                let data = try await self.session.request(redeem ? "billing/codes/redeem" : "billing/codes/preview", method: "POST", body: WireJSON.encode(body))
                guard self.profile?.id == owner else { return }
                let reply = try WireJSON.decode(CodeReply.self, from: data)
                if !redeem, reply.kind == "promo" {
                    let portal = try WireJSON.decode(BillingPortal.self, from: data)
                    open(try portal.validatedURL(websiteOrigin: self.websiteOrigin))
                    return
                }
                guard reply.kind == "gift", [1, 3, 12, 1200].contains(reply.months ?? 0), reply.paid_until != nil else { throw ClientError("INVALID_RESPONSE") }
                result(reply)
                if redeem {
                    await self.loadPage()
                    try? await self.refresh()
                }
            } catch {
                result(nil)
                if let failure = error as? ClientError, failure.terminal || failure.status == 401 { throw failure }
            }
        }
    }
    #endif
    func openBillingPortal(cancel: Bool = false, card: String? = nil, _ open: @escaping (URL) -> Void) {
        guard !deviceLimited else { return }
        guard !fixtures else { error = "FIXTURE_NO_PAYMENT"; return }
        perform {
            var context = CheckoutContext.current
            context.card = card
            let portal = try WireJSON.decode(BillingPortal.self, from: await self.session.request("billing/portal", method: "POST", body: WireJSON.encode(context)))
            let validated = try portal.validatedURL(websiteOrigin: self.websiteOrigin)
            guard let destination = URL(string: validated.absoluteString + (cancel ? "&action=cancel" : "")) else { throw ClientError("INVALID_RESPONSE") }
            open(destination)
        }
    }
    struct DeviceReport: Encodable {
        let available: [String]
        let rules: RemoteRules
    }

    func syncPreferences() async {
        #if os(iOS)
        guard !signingOut, !vpn.busy else { return }
        #endif
        guard let owner = profile?.id, !fixtures, !simulation, !deviceLimited, !needsSignIn else { return }
        let local = traffic
        let order = methods
        do {
            let report = DeviceReport(available: Methods.all, rules: RemoteRules(local, methods: order))
            let data = try await session.request("devices/preferences/sync", method: "POST", body: WireJSON.encode(report))
            let snapshot = try WireJSON.decode(RemoteSnapshot.self, from: data)
            guard snapshot.pending == true, let rules = snapshot.rules, connection == .disconnected,
                  rules.methods.allSatisfy(Methods.all.contains), Set(rules.methods).count == rules.methods.count else { return }
            let catalog = try await trafficCatalog()
            let next = try rules.resolve(local, catalog: catalog)
            guard profile?.id == owner, traffic == local, methods == order, connection == .disconnected,
                  !deviceLimited, !Task.isCancelled else { return }
            #if os(iOS)
            var synced = next
            synced.phoneServicesSaved = true
            try PhoneTrafficStore(owner: owner).save(synced)
            traffic = synced
            #else
            UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: "traffic:v1")
            traffic = next
            #endif
            saveMethods(rules.methods.isEmpty ? Methods.all : rules.methods)
        } catch { /* Retry after the next foreground heartbeat. */ }
    }

    func saveMethods(_ selected: [String]) {
        guard !deviceLimited else { return }
        guard !selected.isEmpty, selected.allSatisfy(Methods.all.contains) else { return }
        methods = selected
        UserDefaults.standard.set(methods, forKey: "methods")
    }
    func connect() {
        guard !deviceLimited else { return }
        #if os(iOS)
        homeUnavailable = false
        guard !stopPending || fixtures else { error = "CLEANUP_UNCONFIRMED"; return }
        #endif
        if simulation {
            controller.connect(country: country, methods: methods)
            return
        }
        guard !fixtures else { error = "FIXTURE_NO_VPN"; return }
        #if targetEnvironment(simulator)
        error = "PHYSICAL_DEVICE_REQUIRED"
        #else
        do { vpn.connect(country: country, methods: methods, routing: try traffic.policy()) }
        catch { self.error = "INVALID_TRAFFIC_RULES" }
        #endif
    }
    func disconnect() async {
        #if os(iOS)
        if !fixtures && !simulation { stopPending = true }
        #endif
        await controller.disconnect()
        #if os(iOS)
        if !fixtures && !simulation && connection == .disconnected { stopPending = false }
        #endif
    }

    #if os(iOS)
    func retryPhoneRestore(disconnectFirst: Bool) {
        perform {
            if disconnectFirst { await self.disconnect() }
            if self.backendVersion == nil { Task { await self.loadVersion() } }
            self.accountPool.reset()
            try await self.refresh()
            Task { await self.reconcileIfAllowed() }
        }
    }

    func seedTrafficIfNeeded() async {
        guard let owner = profile?.id, !deviceLimited, !fixtures, traffic.needsPhoneDefaults,
              traffic.mode == .all || connection == .disconnected else { return }
        let original = traffic
        do {
            let seeded = try original.seededForPhone(from: await trafficCatalog())
            guard !Task.isCancelled, profile?.id == owner, !signingOut, !busy, traffic == original,
                  original.mode == .all || (connection == .disconnected && !vpn.busy) else { return }
            try PhoneTrafficStore(owner: owner).save(seeded)
            traffic = seeded
        } catch { /* Retry on the next visit or when a selective mode is chosen. */ }
    }
    #endif

    func saveTraffic(_ draft: TrafficSelection, editedServices: Bool = false) {
        let owner = profile?.id
        perform {
            #if os(iOS)
            var selection = draft
            if editedServices { selection.phoneServicesSaved = true }
            if selection.needsPhoneDefaults && selection.mode != .all && !self.fixtures {
                selection = try await selection.seededForPhone(from: self.trafficCatalog())
            }
            #else
            let selection = draft
            #endif
            _ = try selection.policy()
            // Fixture accounts cannot start a real tunnel or authenticate cleanup.
            // Simulator lifecycle tests still exercise their injected controller.
            #if os(iOS)
            if self.simulation || (!self.fixtures && (!self.vpn.canForgetPhoneSession || self.stopPending)) {
                await self.disconnect()
            } else if !self.fixtures {
                self.vpn.resetPhoneAccount()
            }
            #else
            if !self.fixtures || self.simulation { await self.disconnect() }
            #endif
            guard self.connection == .disconnected else { throw ClientError("CLEANUP_UNCONFIRMED") }
            guard let owner, self.profile?.id == owner else { throw CancellationError() }
            #if os(iOS)
            if self.fixtures {
                UserDefaults.standard.set(try JSONEncoder().encode(selection), forKey: "traffic:v1")
            } else {
                try PhoneTrafficStore(owner: owner).save(selection)
            }
            #else
            UserDefaults.standard.set(try JSONEncoder().encode(selection), forKey: "traffic:v1")
            #endif
            self.traffic = selection
        }
    }
    func trafficCatalog() async throws -> [TrafficService] {
        let catalog = try WireJSON.decode(TrafficCatalog.self, from: await session.request("vpn/traffic/services"))
        var selection = TrafficSelection(); selection.include.services = catalog.services
        _ = try selection.policy()
        return catalog.services
    }
    func logout() {
        perform {
            #if os(iOS)
            self.signingOut = true
            defer { self.signingOut = false }
            await self.vpn.prepareAccountChange()
            if case .failed(let reason) = self.connection, ClientError(reason).isTransportFailure,
               self.vpn.canForgetPhoneSession {
                self.logoutRecovery = true
                return
            }
            guard self.connection == .disconnected else { throw ClientError("CLEANUP_UNCONFIRMED") }
            do { try await self.session.logout(verifyLostResponse: true) }
            catch let failure as ClientError where failure.isTransportFailure {
                self.logoutRecovery = true
                return
            }
            #else
            if !self.deviceLimited { await self.disconnect() }
            guard self.connection == .disconnected else { throw ClientError("CLEANUP_UNCONFIRMED") }
            try await self.session.logout()
            #endif
            self.resetAccount()
        }
    }
    #if os(iOS)
    func confirmLocalLogout() {
        perform {
            guard self.vpn.canForgetPhoneSession else {
                throw ClientError("CLEANUP_UNCONFIRMED")
            }
            try await self.session.forget()
            self.resetAccount()
        }
    }
    #endif
    func forget() {
        perform {
            // Explicit local reset never claims that server-side logout or quota release succeeded.
            #if os(iOS)
            await self.vpn.prepareAccountChange()
            #else
            if !self.deviceLimited { await self.disconnect() }
            #endif
            guard self.vpn.localTunnelDown else { throw ClientError("TUNNEL_STOP_FAILED") }
            try await self.session.forget(); self.resetAccount()
        }
    }
    private func resetAccount() {
        messageEpoch += 1; messageVisit = MessageVisit(); messagesLoaded = false
        messagesLoading = false; messageAttempt = .distantPast; messageError = false; messageBusy = false
        #if os(iOS)
        pageRequest?.cancel()
        pageLoad = PhonePageLoad()
        vpn.usePhoneJournal(owner: nil)
        #endif
        profile = nil; billing = nil; devices = []; messages = []; countries = nil
        supportRequest = nil; supportImages = []; supportReceipt = nil; supportFrozen = false
        #if os(iOS)
        vpn.resetPhoneAccount()
        stopPending = false
        country = "AUTO"
        traffic = TrafficSelection()
        homeUnavailable = false; logoutRecovery = false; resend = nil
        #endif
        otpSent = false; needsSignIn = false; hasLocalSession = false; page = .home
    }
    func revoke(_ device: Device) {
        perform {
            if device.is_current && !self.deviceLimited { await self.disconnect(); guard self.connection == .disconnected else { throw ClientError("CLEANUP_UNCONFIRMED") } }
            _ = try await self.session.request("devices/" + device.id.uuidString.lowercased(), method: "DELETE")
            if device.is_current { try await self.session.forget(); self.resetAccount() }
            else {
                #if os(iOS)
                self.devices.removeAll { $0.id == device.id }
                #endif
                await self.loadPage()
            }
        }
    }
    private func sendMessageTarget(_ message: AccountMessage, kind: String) async throws {
        guard !fixtures else { return }
        struct Body: Encodable { let revision: Int; let kind: String }
        let data = try await session.request("messages/\(message.id.uuidString.lowercased())/actions", method: "POST", body: WireJSON.encode(Body(revision: message.revision, kind: kind)))
        try WireJSON.decode(MessageTargetReceipt.self, from: data).validate(for: message)
    }
    func messageLinkOpened(_ message: AccountMessage) {
        guard !deviceLimited, message.fresh() else { return }
        messageVisit.linkOpened(message)
        let epoch = messageEpoch
        Task {
            guard epoch == messageEpoch else { return }
            try? await sendMessageTarget(message, kind: "LINK")
        }
    }
    func acknowledge(_ message: AccountMessage, navigate: Bool = false) {
        guard !deviceLimited, message.canAcknowledge, message.fresh(), !messageBusy else { return }
        let epoch = messageEpoch
        messageBusy = true; messageError = false
        Task {
            defer { if epoch == messageEpoch { messageBusy = false } }
            do {
                guard epoch == messageEpoch else { return }
                if navigate { try? await sendMessageTarget(message, kind: "PRIMARY") }
                guard epoch == messageEpoch else { return }
                if !fixtures {
                    let data = try await session.request("messages/\(message.id.uuidString.lowercased())/acknowledgements", method: "POST", body: WireJSON.encode(["revision": message.revision]))
                    try WireJSON.decode(MessageReceipt.self, from: data).validate(for: message)
                }
                guard epoch == messageEpoch, message.fresh() else { return }
                messages.removeAll { $0.key == message.key }
                if navigate { page = ["OPEN_SUBSCRIPTION": Page.subscription, "OPEN_SETTINGS": .settings, "OPEN_ABOUT": .about][message.primary_action?.type ?? ""] ?? page }
            } catch {
                if epoch == messageEpoch { messageError = true }
            }
        }
    }
    func submitSupport(subject: String, description: String, email: String, images: [SupportImage], diagnostics: PhoneDiagnostics? = nil) {
        guard !deviceLimited else { return }
        guard !fixtures else { error = "FIXTURE_NO_VPN"; return }
        perform {
            if self.supportRequest == nil {
                let report = SupportReport(id: UUID(), subject: subject, description: description, email: email, diagnostics: diagnostics)
                _ = try report.multipart(images: images)
                let saved = SupportJournal(report: report, images: images)
                // Account-scoped journal survives lost responses and restarts; only its key is in Keychain.
                guard let account = self.profile?.id else { throw ClientError("REAUTH_REQUIRED") }
                try SupportJournalStore(vault: self.vault).save(WireJSON.encode(saved), account: account)
                self.supportRequest = report; self.supportImages = images; self.supportFrozen = true
            }
            try await self.sendSavedSupport()
        }
    }
    var supportID: UUID? { supportReceipt?.request_id ?? supportRequest?.request_id }
    private var supportKey: String { "support-" + (profile?.id.uuidString ?? "signed-out") }
    private struct SupportJournal: Codable { let report: SupportReport; let images: [SupportImage] }
    func recoverSupport() async {
        guard let account = profile?.id, !fixtures else { return }
        do {
            if let data = try SupportJournalStore(vault: vault).read(account: account) {
                let saved = try WireJSON.decode(SupportJournal.self, from: data)
                supportRequest = saved.report; supportImages = saved.images; supportFrozen = true
            }
            try await supportStatus()
        } catch is CancellationError { return }
        catch { self.error = (error as? ClientError)?.code ?? "NETWORK_UNCERTAIN" }
    }
    private func sendSavedSupport() async throws {
        guard let request = supportRequest else { return }
        let body = try request.multipart(images: supportImages)
        let receipt = try WireJSON.decode(SupportReceipt.self, from: await session.request("support/requests", method: "POST", body: body.body, headers: ["Content-Type": body.contentType]))
        guard supportRequest?.request_id == request.request_id else { throw CancellationError() }
        try acceptSupport(receipt, expectedID: request.request_id)
    }
    private func acceptSupport(_ receipt: SupportReceipt, expectedID: UUID) throws {
        guard receipt.request_id == expectedID else { throw ClientError("INVALID_RESPONSE") }
        // Retain only the account-scoped identifier after acceptance, not attachments/content.
        try vault.save(WireJSON.encode(receipt), account: supportKey + "-receipt")
        if let account = profile?.id { try SupportJournalStore(vault: vault).remove(account: account) }
        supportReceipt = receipt; supportFrozen = true; supportImages = []; supportRequest = nil
    }
    func supportStatus() async throws {
        if supportReceipt == nil, let data = try vault.data(supportKey + "-receipt") {
            supportReceipt = try WireJSON.decode(SupportReceipt.self, from: data)
            supportFrozen = true
        }
        guard let id = supportRequest?.request_id ?? supportReceipt?.request_id else { return }
        do {
            let receipt = try WireJSON.decode(SupportReceipt.self, from: await session.request("support/requests/" + id.uuidString.lowercased()))
            guard supportID == id else { throw CancellationError() }
            try acceptSupport(receipt, expectedID: id)
        } catch let error as ClientError where error.code == "SUPPORT_NOT_FOUND" {
            guard supportRequest?.request_id == id else { throw error }
            #if !os(iOS)
            try await sendSavedSupport()
            #endif
        }
    }
    func retrySupport() {
        guard supportRequest != nil, !fixtures else { return }
        perform { try await self.sendSavedSupport() }
    }
    func newSupport() {
        guard supportReceipt != nil else { return }
        supportRequest = nil; supportImages = []; supportReceipt = nil; supportFrozen = false
        if let account = profile?.id { try? SupportJournalStore(vault: vault).remove(account: account) }
        try? vault.delete(supportKey + "-receipt")
    }
    #if DEBUG
    private func fixture<T: Decodable>(_ name: String, _ type: T.Type) throws -> T {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else { throw ClientError("INVALID_FIXTURE") }
        return try WireJSON.decode(type, from: Data(contentsOf: url))
    }
    #endif
}

func L(_ key: String) -> String {
    localized(key, language: UserDefaults.standard.string(forKey: "language") ?? "system")
}

func localized(_ key: String, language: String) -> String {
    let bundle = language == "system" ? Bundle.main : Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    return bundle.localizedString(forKey: key, value: nil, table: nil)
}
