#if os(iOS)
import SwiftUI
import PrettyLisaCore

// The phone shell follows the shared Android reference; account and tunnel state
// still come from AppModel. macOS keeps its native sidebar and appearance.
enum PhoneStyle {
    static let purple = Color(red: 95 / 255, green: 34 / 255, blue: 217 / 255)
    static let chrome = Color(red: 44 / 255, green: 1 / 255, blue: 109 / 255)
    static let card = Color(red: 228 / 255, green: 228 / 255, blue: 228 / 255)
    static let ink = Color(red: 1 / 255, green: 1 / 255, blue: 1 / 255)
    static let secondary = Color(red: 91 / 255, green: 91 / 255, blue: 91 / 255)
    static let mint = Color(red: 81 / 255, green: 214 / 255, blue: 202 / 255)
    static let lilac = Color(red: 172 / 255, green: 115 / 255, blue: 255 / 255)
    static let danger = Color(red: 200 / 255, green: 43 / 255, blue: 40 / 255)
    static func font(_ size: CGFloat = 16, _ weight: Font.Weight = .regular, relativeTo: Font.TextStyle = .body) -> Font {
        .custom("Rubik-Light", size: size, relativeTo: relativeTo).weight(weight)
    }
}

struct PhoneCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 18, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .foregroundStyle(PhoneStyle.ink)
            .background(PhoneStyle.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct PhoneActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(PhoneStyle.font(17, .bold))
            .frame(maxWidth: .infinity, minHeight: 54).padding(.horizontal, 12)
            .foregroundStyle(PhoneStyle.ink)
            .background(PhoneStyle.mint, in: RoundedRectangle(cornerRadius: 13))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
    }
}

struct IOSRootView<Banners: View>: View {
    @ObservedObject var model: AppModel
    let onLogout: () -> Void
    @ViewBuilder var banners: () -> Banners
    @AppStorage("language") private var language = "system"
    @State private var advanced = false
    @State private var supportDirty = false
    @State private var discardSupport = false
    @State private var editing: Device?
    private var signedIn: Bool { model.profile != nil && !model.needsSignIn }
    private var nested: Bool { advanced || ![.home, .settings, .about].contains(model.page) }
    private var selectedTab: AppModel.Page {
        switch model.page {
        case .subscription, .devices: return .settings
        case .support: return .about
        case .messages: return .home
        default: return model.page
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            header
            banners().font(PhoneStyle.font(13))
            if model.restoring {
                VStack(spacing: 16) {
                    ProgressView().tint(PhoneStyle.mint)
                    Text(L("ui_restoring_session")).foregroundStyle(PhoneStyle.card)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("restoring-session")
            } else if signedIn {
                if nested { backButton }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(advanced ? "advanced" : model.page.rawValue)
                    .environment(\.colorScheme, .light)
            } else {
                IOSLoginView(model: model, language: language, documentLanguage: selectedLanguage.code)
                    .environment(\.colorScheme, .light)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            footer
        }
        .font(PhoneStyle.font()).tint(PhoneStyle.purple)
        .background(PhoneStyle.purple)
        .background(PhoneStyle.chrome.ignoresSafeArea())
        // The supplied reference uses fixed light cards in its purple shell in both OS themes.
        // System sheets/forms remain light too so their field contrast matches those cards.
        .alert(L("ui_remove_local_session"), isPresented: $model.logoutRecovery) {
            Button(L("ui_retry")) { model.logout() }
            Button(L("ui_remove_and_sign_in"), role: .destructive) { model.confirmLocalLogout() }
            Button(L("ui_cancel"), role: .cancel) {}
        } message: {
            Text(L("error_0") + "\n\n" + L("ui_this_removes_local_credentials_and_opens_sign_in_it_does_not_conf"))
        }
        .onChange(of: model.page) { _, _ in advanced = false; editing = nil; supportDirty = false }
        .onChange(of: signedIn) { _, _ in editing = nil }
        .onChange(of: model.deviceLimited) { _, _ in editing = nil }
    }
    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image("BrandMark").resizable().renderingMode(.template).scaledToFit()
                    .frame(width: 34, height: 44).accessibilityHidden(true)
                Text("PrettyLisaVPN").font(PhoneStyle.font(20, .bold)).lineLimit(1).minimumScaleFactor(0.7)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("header-brand")
            Spacer(minLength: 6)
            Menu {
                Picker(L("apple_language"), selection: $language) {
                    Text(L("apple_system")).tag("system")
                    ForEach(Self.languages, id: \.code) { item in Text(item.native).tag(item.code) }
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(selectedLanguage.flag)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedLanguage.english)
                        Text(selectedLanguage.native).opacity(0.8)
                    }.font(PhoneStyle.font(10, .medium, relativeTo: .caption))
                }.padding(.vertical, 10)
            }.accessibilityLabel(L("apple_language")).accessibilityIdentifier("language-picker")
        }.foregroundStyle(PhoneStyle.card).padding(.horizontal, 20).padding(.vertical, 10)
            .background(PhoneStyle.chrome, ignoresSafeAreaEdges: .top)
    }
    private struct Language {
        let code: String; let english: String; let native: String; let flag: String
    }
    private static var languages: [Language] { [
        Language(code: "en", english: "English", native: "English", flag: "🇬🇧"),
        Language(code: "ru", english: "Russian", native: "Русский", flag: "🇷🇺"),
        Language(code: "de", english: "German", native: "Deutsch", flag: "🇩🇪"),
        Language(code: "es", english: "Spanish", native: "Español", flag: "🇪🇸"),
        Language(code: "fr", english: "French", native: "Français", flag: "🇫🇷"),
        Language(code: "zh-Hans", english: "Chinese", native: "简体中文", flag: "🇨🇳")
    ] }
    private var selectedLanguage: Language {
        let code = language == "system" ? Bundle.main.preferredLocalizations.first ?? "en" : language
        return Self.languages.first { $0.code == code } ?? Self.languages[0]
    }
    private var backButton: some View {
        HStack {
            Button {
                if model.page == .support && supportDirty && !model.supportFrozen { discardSupport = true }
                else if editing != nil { editing = nil }
                else if advanced { advanced = false }
                else { model.page = selectedTab }
            } label: { Image(systemName: "arrow.left").font(.title2).frame(width: 44, height: 44) }
                .disabled(model.page == .support && model.busy)
                .accessibilityLabel(L("ios_back")).accessibilityIdentifier("nav-back")
                .alert(L("ui_discard_draft"), isPresented: $discardSupport) {
                    Button(L("ui_cancel"), role: .cancel) {}
                    Button(L("ui_discard"), role: .destructive) { model.page = .about }
                }
            Spacer()
        }.foregroundStyle(PhoneStyle.card).padding(.horizontal, 12).padding(.top, 8)
    }
    @ViewBuilder private var content: some View {
        if model.deviceLimited { DeviceLimitView(model: model) }
        else if advanced {
            SettingsView(model: model).scrollContentBackground(.hidden).background(PhoneStyle.card)
        } else {
            switch model.page {
            case .home: IOSHomeView(model: model)
            case .settings: settings
            case .about: IOSAboutView(model: model, documentLanguage: selectedLanguage.code)
            case .devices:
                if let editing {
                    RemoteEditor(model: model, device: editing).id(editing.id)
                } else {
                    IOSDevicesView(model: model) { editing = $0 }
                }
            case .subscription: PhoneSubscription(model: model)
            case .messages: MessagesView(model: model).scrollContentBackground(.hidden).background(PhoneStyle.card)
            case .support: PhoneSupport(model: model, dirty: $supportDirty)
            }
        }
    }
    private var settings: some View {
        PhonePage(title: L("settings")) {
            settingsRow("ui_subscription", detail: "ui_manage_your_plan_and_payments", icon: "creditcard", id: "settings-subscription") { model.page = .subscription }
            settingsRow("ui_devices", detail: "ui_manage_account_access", icon: "desktopcomputer", id: "settings-devices") { model.page = .devices }
            settingsRow("advanced_settings", detail: "apple_methods", icon: "gearshape", id: "settings-advanced") { advanced = true }
            settingsRow("ui_sign_out", detail: model.signingOut ? "processing" : "dash_end_session", icon: "rectangle.portrait.and.arrow.right", id: "settings-logout", danger: true, action: onLogout)
                .disabled(model.busy)
        }
    }
    private func settingsRow(_ title: String, detail: String, icon: String, id: String, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 25)).frame(width: 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L(title)).font(PhoneStyle.font(17, .bold))
                    Text(L(detail)).font(PhoneStyle.font(12)).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !danger { Image(systemName: "arrow.right") }
            }.padding(20).frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
                .foregroundStyle(danger ? PhoneStyle.card : PhoneStyle.ink)
                .background(danger ? PhoneStyle.danger : PhoneStyle.card, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 16) {
            if signedIn && !model.restoring && !nested {
                HStack(alignment: .top, spacing: 4) {
                    tab(.home, icon: "house")
                    tab(.settings, icon: "gearshape")
                    tab(.about, icon: "info.circle")
                }
            }
            Text("frontend \(PhoneVersion.display(model.version) ?? L("unavailable")) · backend \(model.backendVersion.flatMap(PhoneVersion.display) ?? L("unavailable"))")
                .font(PhoneStyle.font(10, .medium, relativeTo: .caption)).foregroundStyle(PhoneStyle.mint)
                .accessibilityIdentifier("component-versions")
        }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PhoneStyle.chrome, ignoresSafeAreaEdges: .bottom)
    }
    private func tab(_ page: AppModel.Page, icon: String) -> some View {
        let selected = selectedTab == page
        return Button { advanced = false; model.page = page } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 22, weight: .medium))
                    .frame(width: 50, height: 38)
                    .foregroundStyle(selected ? PhoneStyle.ink : PhoneStyle.card)
                    .background(selected ? PhoneStyle.mint : .clear, in: RoundedRectangle(cornerRadius: 13))
                Text(L(page.key)).font(PhoneStyle.font(11, .medium, relativeTo: .caption))
                    .foregroundStyle(selected ? PhoneStyle.mint : PhoneStyle.card)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("nav-" + page.rawValue)
            .disabled(model.deviceLimited && page == .about)
            .opacity(model.deviceLimited && page == .about ? 0.45 : 1)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PhonePage<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let title { Text(title).font(PhoneStyle.font(29, .bold, relativeTo: .largeTitle)).foregroundStyle(PhoneStyle.card) }
                content()
            }.padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
    }
}

private struct IOSLoginView: View {
    @ObservedObject var model: AppModel
    let language: String
    let documentLanguage: String
    @State private var email = ""
    @State private var code = ""
    @State private var validation: String?
    @State private var forget = false
    @FocusState private var focused: Bool

    private func label(_ key: String) -> String { localized(key, language: language) }
    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.otpSent {
                        Button(action: changeEmail) {
                            Image(systemName: "arrow.left").font(.title2).frame(width: 48, height: 48)
                        }.accessibilityLabel(label("ios_back")).disabled(model.busy)
                    }
                    if model.hasLocalSession && !model.needsSignIn && !model.vpn.localTunnelDown {
                        Button(label("vpn_disconnect")) { model.retryPhoneRestore(disconnectFirst: true) }
                            .buttonStyle(PhoneActionStyle()).disabled(model.busy)
                            .accessibilityIdentifier("login-disconnect")
                    }
                    Text(label(model.otpSent ? "ui_enter_the_code" : "ui_sign_in_by_email"))
                        .font(PhoneStyle.font(28, .semibold, relativeTo: .largeTitle))
                        .accessibilityIdentifier("login-heading")
                    form
                    if model.hasLocalSession && model.error != nil && !model.otpSent {
                        if !model.needsSignIn {
                            Button(label("ui_retry")) { model.retryPhoneRestore(disconnectFirst: false) }
                                .buttonStyle(PhoneActionStyle()).disabled(model.busy)
                        }
                        Button(label("ui_sign_in_again")) { forget = true }
                            .accessibilityIdentifier("session-recovery")
                    }
                    if !model.vpn.localTunnelDown && (!model.hasLocalSession || model.needsSignIn) {
                        Button(label("vpn_disconnect")) { Task { await model.disconnect() } }
                            .buttonStyle(PhoneActionStyle()).disabled(model.busy)
                            .accessibilityIdentifier("login-disconnect")
                    }
                    Spacer(minLength: 0)
                    documents
                }
                .foregroundStyle(PhoneStyle.card).tint(PhoneStyle.card)
                .padding(20).frame(maxWidth: 600, minHeight: bounds.size.height, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively)
        }
        .confirmationDialog(label("ui_remove_local_session"), isPresented: $forget, titleVisibility: .visible) {
            Button(label("ui_remove_and_sign_in"), role: .destructive) { model.forget() }
        } message: { Text(label("ui_this_removes_local_credentials_and_opens_sign_in_it_does_not_conf")) }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.otpSent ? String(format: label("ui_enter_the_code_sent_to_0"), address)
                               : label("ui_we_will_email_you_a_one_time_sign_in_code"))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                let title = label(model.otpSent ? "ui_6_digit_code" : "ui_email")
                Text(title).font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.secondary)
                Group {
                    if model.otpSent {
                        TextField("", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                            .onChange(of: code) { _, value in
                                code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                                validation = nil
                            }.accessibilityIdentifier("otp")
                    } else {
                        TextField("", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onChange(of: email) { _, _ in validation = nil }
                            .accessibilityIdentifier("email")
                    }
                }
                .accessibilityLabel(title).focused($focused).disabled(model.busy)
                .textFieldStyle(.plain).padding(.horizontal, 16).frame(minHeight: 56)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(
                    focused ? PhoneStyle.purple : Color.gray, lineWidth: focused ? 2 : 1))
                .submitLabel(.continue).onSubmit(submit)
                if let validation {
                    Text(label(validation)).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.danger)
                }
            }
            if model.otpSent {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = model.resend?.remaining() ?? 0
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { otpLinks(seconds) }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 0) { otpLinks(seconds) }
                    }
                }
            }
            Button(action: submit) {
                Text(label(model.busy ? "processing" : model.otpSent ? "ui_sign_in" : "ui_continue"))
                    .font(PhoneStyle.font(16, .semibold)).frame(maxWidth: .infinity, minHeight: 52)
                    .background(model.busy ? PhoneStyle.ink.opacity(0.1) : PhoneStyle.mint,
                                in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(model.busy).accessibilityIdentifier("auth-submit")
        }
        .padding(20).foregroundStyle(PhoneStyle.ink).tint(PhoneStyle.purple)
        .background(PhoneStyle.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(PhoneStyle.lilac.opacity(0.2)))
    }

    @ViewBuilder private func otpLinks(_ seconds: Int) -> some View {
        let title = seconds > 0 ? String(format: label("ui_resend_in_0_s"), String(seconds))
                                : label("ui_resend_the_code")
        otpLink(title, enabled: seconds == 0 && !model.busy) {
            code = ""; validation = nil
            model.requestOTP(address)
        }.accessibilityIdentifier("otp-resend")
        otpLink(label("ui_change_email"), enabled: !model.busy, action: changeEmail)
            .accessibilityIdentifier("change-email")
    }

    private func otpLink(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(PhoneStyle.font(12, .medium, relativeTo: .caption))
                .underline(enabled).multilineTextAlignment(.leading)
                .foregroundStyle(enabled ? PhoneStyle.chrome : PhoneStyle.secondary)
                .padding(.horizontal, 4).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private func changeEmail() {
        code = ""; validation = nil; model.error = nil; model.otpSent = false
    }

    private func submit() {
        guard !model.busy else { return }
        if model.otpSent {
            guard code.count == 6 else { validation = "ui_enter_all_6_digits"; return }
            model.login(email: address, code: code)
        } else {
            guard address.count <= 254,
                  address.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
            else { validation = "ui_enter_a_valid_email"; return }
            model.requestOTP(address)
        }
        focused = false
    }

    private var documents: some View {
        let site = PhoneDocuments.site(documentLanguage)
        return VStack(alignment: .leading, spacing: 0) {
            Link(destination: site) {
                HStack(spacing: 6) {
                    Text("prettylisavpn.com").font(PhoneStyle.font(16, .semibold))
                    Image(systemName: "arrow.up.right").font(.caption.bold())
                }.foregroundStyle(PhoneStyle.mint).frame(minHeight: 44)
            }.accessibilityIdentifier("login-website")
            Divider().overlay(PhoneStyle.card.opacity(0.35)).padding(.bottom, 4)
            ForEach(PhoneDocuments.keys, id: \.self) { document in
                Link(destination: site.appendingPathComponent("legal/\(document)", isDirectory: true)) {
                    Text(label("legal_" + document)).font(PhoneStyle.font(13))
                        .multilineTextAlignment(.leading).foregroundStyle(PhoneStyle.card)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.accessibilityIdentifier("login-" + document)
            }
        }
    }
}

private struct IOSHomeView: View {
    @ObservedObject var model: AppModel
    @Environment(\.locale) private var locale
    @State private var choosingCountry = false
    private var canStart: Bool {
        if model.stopPending && !model.fixtures { return false }
        switch model.connection {
        case .disconnected: return true
        case .failed: return model.simulation || model.vpn.localTunnelDown
        default: return false
        }
    }
    @State private var confirmRestart = false
    @State private var region: PhoneRegion?
    @State private var locating = false
    private var status: String {
        switch model.connection {
        case .verifying: return "vpn_checking"
        case .reconnecting: return "vpn_reconnecting"
        case .failed: return "ui_not_connected"
        default: return HomeView(model: model).stateKey
        }
    }
    private var displayedMethod: String? {
        switch model.connection {
        case .connected(let method): return method
        case .verifying, .reconnecting: return model.vpn.lease?.method ?? model.vpn.currentMethod
        default: return nil
        }
    }
    private var plan: String {
        model.profile.map { PhonePlan.label($0.plan) } ?? L("unavailable")
    }
    var body: some View {
        PhonePage {
            PhoneCard {
                field("dash_account", model.profile?.email ?? "")
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 36) { accountDetails }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 12) { accountDetails }
                }
                if let seconds = model.profile?.entitlements?.remaining {
                    HStack {
                        Text(L("free_time_remaining"))
                        Spacer()
                        Text("\(max(0, seconds) / 60):" + String(format: "%02d", max(0, seconds) % 60)).monospacedDigit()
                    }.font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
                }
            }
            PhoneCard {
                Text(L("dash_where")).font(PhoneStyle.font(18, .bold))
                if model.homeUnavailable && canStart {
                    Text(L("error_0")).font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.secondary)
                    Button(L("ui_retry")) { Task { await model.loadPage() } }
                        .buttonStyle(.bordered).disabled(model.busy)
                }
                Button { choosingCountry = true } label: {
                    HStack(spacing: 8) {
                        location(model.countries?.countries.first { $0.country_code == model.country })
                        Image(systemName: "chevron.down").font(.caption)
                    }.padding(.horizontal, 18).frame(minHeight: 44)
                        .foregroundStyle(PhoneStyle.purple)
                        .overlay(Capsule().stroke(PhoneStyle.purple.opacity(0.4), lineWidth: 1.2))
                }.buttonStyle(.plain).disabled(!canStart || model.countries == nil).accessibilityIdentifier("country-picker")
                if model.countries?.autopilot.available == false { Text(L("dash_no_countries")).font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary) }
                Button(L(canStart ? "dash_connect" : "vpn_disconnect")) {
                    if canStart { model.connect() } else { Task { await model.disconnect() } }
                }.buttonStyle(PhoneActionStyle())
                    .disabled(canStart ? model.busy || model.vpn.busy || model.homeUnavailable || model.countries == nil : model.connection == .disconnecting)
                    .accessibilityIdentifier(canStart ? "connect" : "disconnect")
                connectionDetails
                Divider().overlay(PhoneStyle.secondary.opacity(0.3))
                networkDetails
            }
            PhoneCard {
                TrafficRoutingView(model: model)
            }
            if !model.messages.isEmpty {
                Button(L("ui_account_messages") + " (\(model.messages.count))") { model.page = .messages }
                    .buttonStyle(PhoneActionStyle())
            }
        }.refreshable { await model.loadPage() }
            .sheet(isPresented: $choosingCountry) { countrySheet }
    }

    @ViewBuilder private var connectionDetails: some View {
        Text(L(status)).font(PhoneStyle.font(16, .medium)).accessibilityIdentifier("vpn-status")
            .accessibilityAddTraits(.updatesFrequently)
        if case .connecting(let method) = model.connection {
            let name = Methods.label(method)
            let previous = model.vpn.previousMethod
            VStack(alignment: .leading, spacing: 6) {
                Text(previous.map { String(format: L("vpn_switching_method"), Methods.label($0), name) }
                        ?? String(format: L("vpn_trying_method"), name)).accessibilityIdentifier("vpn-attempt")
                Text(L("vpn_first_connection_hint")).foregroundStyle(PhoneStyle.secondary)
            }.font(PhoneStyle.font(12))
        }
        if let method = displayedMethod {
            HStack(spacing: 4) {
                Text(Methods.label(method)).font(PhoneStyle.font(14))
                Button { confirmRestart = true } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 40, height: 40)
                }.foregroundStyle(PhoneStyle.purple).accessibilityLabel(L("vpn_reset_methods"))
                    .disabled(model.fixtures || model.stopPending)
            }.alert(L("vpn_reset_title"), isPresented: $confirmRestart) {
                Button(L("vpn_reset_confirm")) {
                    let owner = model.profile?.id
                    Task {
                        await model.disconnect()
                        guard model.profile?.id == owner, owner != nil, !model.needsSignIn,
                              model.connection == .disconnected, !model.stopPending else { return }
                        model.connect()
                    }
                }
                Button(L("ui_cancel"), role: .cancel) {}
            } message: { Text(L("vpn_reset_description")) }
        }
        if case .failed(let code) = model.connection {
            Text(model.stopPending ? L("vpn_cleanup") : (code == "FREE_QUOTA_EXHAUSTED" ? errorText(code) : L("vpn_failed")))
                .foregroundStyle(PhoneStyle.danger).font(PhoneStyle.font(12))
        }
    }

    private var networkDetails: some View {
        let verified = model.connection.protected && !model.simulation
        let code = verified ? model.vpn.lease?.country : region?.country
        let ip = verified ? model.vpn.verifiedIP : region?.ip
        let location = [verified ? nil : region?.city, code.map(countryName)].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: 8) {
            if locating && !verified { ProgressView().tint(PhoneStyle.purple) }
            else { Text(flag(code ?? "")) }
            VStack(alignment: .leading, spacing: 2) {
                Text(L("dash_region") + ": " + (location.isEmpty ? L(locating ? "vpn_location_loading" : "unavailable") : location))
                if !locating || verified { Text("IP: " + (ip ?? L("unavailable"))).textSelection(.enabled) }
            }.font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
        }.accessibilityIdentifier(verified ? "verified-egress" : "home-network")
            .task(id: model.connection) {
                region = nil
                locating = false
                guard !model.fixtures, !model.simulation else { return }
                guard canStart, model.vpn.localTunnelDown else {
                    if !verified { locating = true }
                    return
                }
                locating = true
                let result = await PhoneRegion.lookup()
                guard !Task.isCancelled else { return }
                region = result
                locating = false
            }
    }

    private var countrySheet: some View {
        let countries = model.countries?.countries ?? []
        let top = countries.sorted { $0.quality > $1.quality }.prefix(3)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("dash_where")).font(PhoneStyle.font(20, .bold))
                    Spacer()
                    Button(L("ui_close")) { choosingCountry = false }.foregroundStyle(PhoneStyle.purple)
                }
                countryOption(nil)
                Divider()
                if !top.isEmpty {
                    Text(L("dash_top")).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
                    ForEach(top) { countryOption($0) }
                    Divider()
                }
                Text(L("dash_all_countries")).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
                ForEach(countries) { countryOption($0) }
                if countries.isEmpty { Text(L("dash_no_countries")) }
            }.padding(20)
        }.foregroundStyle(PhoneStyle.ink).environment(\.colorScheme, .light)
            .presentationBackground(PhoneStyle.card).presentationDragIndicator(.visible)
    }
    private func countryOption(_ country: Country?) -> some View {
        let code = country?.country_code ?? "AUTO"
        return Button {
            model.country = code
            choosingCountry = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").foregroundStyle(PhoneStyle.purple).opacity(model.country == code ? 1 : 0)
                location(country)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(country?.available == false || !canStart)
            .opacity(country?.available == false ? 0.55 : 1)
            .accessibilityAddTraits(model.country == code ? .isSelected : [])
    }
    @ViewBuilder private func location(_ country: Country?) -> some View {
        Text(country.map { flag($0.country_code) } ?? "🌐")
        Text(country.map { countryName($0.country_code) } ?? L("ui_autopilot"))
            .font(PhoneStyle.font(15)).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if let country {
            HStack(alignment: .center, spacing: 6) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(1..<4) { level in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(level <= country.signalBars ? PhoneStyle.purple : Color.gray.opacity(0.3))
                            .frame(width: 5, height: CGFloat(5 + 4 * level))
                    }
                }
                Text(String(country.quality)).font(PhoneStyle.font(14, .semibold)).monospacedDigit()
            }.foregroundStyle(PhoneStyle.purple).fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(format: L("location_quality"), String(country.quality)))
        }
    }
    @ViewBuilder private var accountDetails: some View {
        field("dash_plan", plan)
        field("dash_devices", "\(model.profile?.active_device_count ?? 0) / 5")
    }
    private func field(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L(key)).font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
            Text(value).font(PhoneStyle.font(16, .semibold)).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func countryName(_ code: String) -> String { locale.localizedString(forRegionCode: code) ?? code }
    private func flag(_ code: String) -> String {
        guard code.count == 2, code.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) else { return "🌐" }
        return String(String.UnicodeScalarView(code.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }
}

struct PhonePageLoader: View {
    var body: some View {
        ProgressView().tint(PhoneStyle.card).controlSize(.large)
            .frame(maxWidth: .infinity, minHeight: 140).accessibilityIdentifier("account-loading")
    }
}

struct PhoneLoadFailure: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Text(L("unavailable")).foregroundStyle(PhoneStyle.card)
        Button(L("ui_retry")) { Task { await model.loadPage() } }.buttonStyle(PhoneActionStyle())
    }
}

struct IOSDevicesView: View {
    @ObservedObject var model: AppModel
    var manage: (Device) -> Void = { _ in }
    @State private var revoke: Device?
    var body: some View {
        PhonePage {
            if !model.deviceLimited {
                TVScanner(model: model)
            } else {
                Text(L("ui_devices")).font(PhoneStyle.font(29, .bold)).foregroundStyle(PhoneStyle.card)
            }
            let visible = model.waitingForPage ? [] : model.devices.filter(\.visibleOnPhone)
            if model.waitingForPage { PhonePageLoader() }
            else if model.pageLoad.failed { PhoneLoadFailure(model: model) }
            else if visible.isEmpty { Text(L("ui_no_devices_to_display")).foregroundStyle(PhoneStyle.card) }
            ForEach(visible) { device in
                PhoneCard {
                    let canEdit = device.manageableTV && !model.deviceLimited && !model.fixtures
                    let details = VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(device.device_name).font(PhoneStyle.font(18, .bold))
                            Spacer()
                            if canEdit {
                                HStack(spacing: 4) {
                                    Text(L("remote_manage"))
                                    Image(systemName: "chevron.right")
                                }.font(PhoneStyle.font(14, .medium)).foregroundStyle(PhoneStyle.purple)
                            }
                        }
                        if device.is_current {
                            Text(L("ui_current_device")).font(PhoneStyle.font(17, .bold)).padding(.horizontal, 14).padding(.vertical, 8)
                                .background(PhoneStyle.lilac, in: RoundedRectangle(cornerRadius: 10))
                        }
                        Text(L(device.status == "PENDING" ? "device_pending" : "ui_active"))
                            .font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("id").foregroundStyle(PhoneStyle.secondary)
                            Text(device.id.uuidString.lowercased()).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        }.font(PhoneStyle.font(12))
                        date("dash_added", device.created_at)
                        date("dash_last_login", device.last_login_at)
                    }.contentShape(Rectangle())
                    if canEdit {
                        Button { manage(device) } label: { details }.buttonStyle(.plain)
                    } else {
                        details
                    }
                    Button(L("ui_revoke_access_26")) { revoke = device }.buttonStyle(PhoneActionStyle())
                        .disabled(model.busy || model.fixtures).accessibilityIdentifier("device-revoke")
                }
            }
        }.refreshable { await model.loadPage() }
            .confirmationDialog(L("ui_revoke_access"), isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }), titleVisibility: .visible) {
                if let device = revoke { Button(L("ui_yes_revoke"), role: .destructive) { model.revoke(device) } }
            } message: { Text(L("ui_this_device_will_lose_account_access_revoking_this_device_ends_it")) }
    }
    private func date(_ key: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L(key)).font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
            Text(value.map(formatDate) ?? L("unavailable")).font(PhoneStyle.font(16, .bold))
        }
    }
}

private enum PhoneDocuments {
    static let keys = ["terms", "privacy", "refunds", "payments"]
    static let icons = ["terms": "📄", "privacy": "🔐", "refunds": "↩️", "payments": "💳"]
    static func label(_ key: String) -> String { "legal_" + key }
    static func site(_ language: String) -> URL {
        let locale = language == "zh-Hans" ? "zh" : language
        let prefix = locale == "ru" ? "" : "/" + locale
        return URL(string: "https://prettylisavpn.com\(prefix)/")!
    }
}

private struct IOSAboutView: View {
    @State private var question = faqEntries[0]
    @ObservedObject var model: AppModel
    let documentLanguage: String
    @Environment(\.openURL) private var openURL
    @State private var linkFailed = false
    var body: some View {
        PhonePage(title: L("about")) {
            HStack(alignment: .top, spacing: 30) {
                version("frontend", PhoneVersion.display(model.version) ?? L("unavailable"))
                version("backend", model.backendVersion.flatMap(PhoneVersion.display) ?? L("unavailable"))
            }.foregroundStyle(PhoneStyle.card)
            PhoneCard {
                Text("faq").font(PhoneStyle.font(18, .bold))
                Menu {
                    ForEach(faqEntries) { entry in
                        Button(L("faq_\(entry.id)_q")) { question = entry }
                            .accessibilityIdentifier("faq-\(entry.id)")
                    }
                } label: {
                    HStack(spacing: 10) {
                        Text(L("faq_\(question.id)_q")).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.down").font(.caption)
                    }.font(PhoneStyle.font(16, .medium)).foregroundStyle(PhoneStyle.ink)
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(PhoneStyle.purple, lineWidth: 2))
                }.accessibilityIdentifier("faq-select")
                FAQAnswer(entry: question) { model.page = .support }
                    .font(PhoneStyle.font(15)).frame(maxWidth: .infinity, alignment: .leading).id(question.id)
            }
            PhoneCard {
                Text(L("legal_documents")).font(PhoneStyle.font(18, .bold))
                Text(L("legal_intro")).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
                VStack(spacing: 10) {
                    ForEach(PhoneDocuments.keys, id: \.self) { key in
                        Button {
                            let url = PhoneDocuments.site(documentLanguage)
                                .appendingPathComponent("legal/\(key)", isDirectory: true)
                            openURL(url) { accepted in linkFailed = !accepted }
                        } label: {
                            HStack(spacing: 12) {
                                Text(PhoneDocuments.icons[key] ?? "📄").accessibilityHidden(true)
                                Text(L(PhoneDocuments.label(key))).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "arrow.up.right")
                            }.font(PhoneStyle.font(15)).foregroundStyle(PhoneStyle.chrome).padding(14)
                                .background(PhoneStyle.lilac.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).accessibilityIdentifier("about-document-" + key)
                    }
                }
                if linkFailed { Text(L("legal_open_failed")).foregroundStyle(PhoneStyle.danger) }
            }
            PhoneCard {
                Text(L("about_support_title")).font(PhoneStyle.font(18, .bold))
                Text(L("about_support_prompt")).font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
                Button(L("about_contact_support")) { model.page = .support }.buttonStyle(PhoneActionStyle())
                    .accessibilityIdentifier("about-support")
            }
            DisclosureGroup(L("ios_legal")) {
                VStack(alignment: .leading, spacing: 16) {
                    Link("prettylisavpn.com", destination: URL(string: "https://prettylisavpn.com")!)
                    Text(L("apple_licenses"))
                    Text(L("apple_full_tunnel"))
                    Text("Rubik · SIL Open Font License 1.1")
                }.font(PhoneStyle.font(12)).padding(.top, 12)
            }.font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.card).tint(PhoneStyle.card)
            Text("inspired by love of my life, Lisa").font(PhoneStyle.font(11)).foregroundStyle(PhoneStyle.card.opacity(0.8))
        }
    }
    private func version(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(PhoneStyle.font(12))
            Text(value).font(PhoneStyle.font(14)).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

#if os(iOS)
struct GiftEntry: View {
    @ObservedObject var model: AppModel
    let billing: BillingOverview
    @Environment(\.openURL) private var openURL
    @State private var code = ""
    @State private var preview: Int?
    @State private var message = ""
    static var labels: [String] {
        switch CheckoutContext.current.language {
        case "ru": return ["промокод или сертификат", "применить", "активировать сертификат", "сертификат активирован", "код недоступен", "пожизненно ∞", "сначала отключите автопродление", "сначала завершите оплату"]
        case "de": return ["aktions- oder geschenkcode", "anwenden", "gutschein aktivieren", "gutschein aktiviert", "code nicht verfügbar", "lebenslang ∞", "zuerst automatische verlängerung deaktivieren", "zuerst zahlung abschließen"]
        case "es": return ["código promocional o regalo", "aplicar", "activar regalo", "regalo activado", "código no disponible", "de por vida ∞", "desactiva la renovación automática", "completa el pago pendiente"]
        case "fr": return ["code promo ou cadeau", "appliquer", "activer le cadeau", "cadeau activé", "code indisponible", "à vie ∞", "désactivez le renouvellement automatique", "terminez le paiement en cours"]
        case "zh": return ["优惠码或礼品码", "使用", "激活礼品", "已激活", "代码不可用", "终身 ∞", "请先关闭自动续订", "请先完成付款"]
        default: return ["promo or gift code", "apply", "activate gift", "gift activated", "code unavailable", "lifetime ∞", "turn off auto-renewal first", "complete the pending payment first"]
        }
    }
    var body: some View {
        let labels = Self.labels
        if !message.isEmpty { Text(message) }
        if billing.plan != "PLATINUM" && billing.lifetime != true {
            DisclosureGroup {
                if billing.auto_renew || billing.pending_operation_id != nil {
                    Text(labels[billing.auto_renew ? 6 : 7])
                } else {
                    TextField(labels[0], text: $code)
                        .textFieldStyle(.roundedBorder).foregroundStyle(PhoneStyle.ink)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .onChange(of: code) { _, _ in preview = nil; if !code.isEmpty { message = "" } }
                    if let months = preview {
                        let term = months == 1200 ? labels[5] : DateComponentsFormatter.localizedString(from: DateComponents(month: months), unitsStyle: .full) ?? ""
                        Text(verbatim: "premium · " + term + " · 0 ₽")
                    }
                    Button(labels[preview == nil ? 1 : 2]) {
                        let redeem = preview != nil
                        model.applyCode(code, redeem: redeem, open: { openURL($0) }) { reply in
                            guard let reply else { message = labels[4]; return }
                            if redeem {
                                preview = nil
                                code = ""
                                message = labels[3]
                            } else { preview = reply.months }
                        }
                    }.disabled(!(3...32).contains(code.count))
                }
            } label: { Label(labels[0], systemImage: "gift") }
            .font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.card)
            .tint(PhoneStyle.card).padding(.horizontal, 8)
            .disabled(model.busy || model.fixtures)
        }
    }
}
#endif
