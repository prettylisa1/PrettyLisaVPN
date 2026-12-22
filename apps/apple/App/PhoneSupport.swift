#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import PrettyLisaCore

struct PhoneSupport: View {
    @ObservedObject var model: AppModel
    @Binding var dirty: Bool
    @Environment(\.locale) private var locale
    @State private var subject = ""
    @State private var details = ""
    @State private var email = ""
    @State private var files: [Attachment] = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var source = false
    @State private var library = false
    @State private var importer = false
    @State private var loading = false
    @State private var failure = false
    @State private var diagnostics = true
    @State private var preview = false
    @State private var progress: Int?
    @State private var recovering = true

    private struct Attachment: Identifiable {
        let id = UUID()
        let name: String
        let image: SupportImage
    }

    @State private var snapshot: PhoneDiagnostics?
    private var bodyText: String { details.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: String { subject.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            PhoneSupportInput.valid(subject: title, description: bodyText, email: address)
    }
    private var modified: Bool {
        !subject.isEmpty || !details.isEmpty || !files.isEmpty || email != (model.profile?.email ?? "")
    }

    var body: some View {
        PhonePage(title: L("ui_help_and_support")) {
            PhoneCard {
                if model.supportFrozen { receipt }
                else { form.disabled(model.busy || loading || recovering) }
                if let progress, model.busy {
                    Text(String(format: L("dash_upload_progress"), progress))
                    ProgressView(value: Double(progress), total: 100).tint(PhoneStyle.purple)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: modified) { _, value in dirty = value }
        .onChange(of: model.busy) { _, busy in if !busy { progress = nil } }
        .onReceive(NotificationCenter.default.publisher(for: SecureHTTPTransport.supportProgress)
            .receive(on: RunLoop.main)) { notification in
                if model.busy { progress = notification.userInfo?["percent"] as? Int }
            }
        .task {
            snapshot = PhoneDiagnostics(version: model.version, server: model.backendVersion.flatMap(PhoneVersion.display),
                                        language: locale.language.languageCode?.identifier ?? "en",
                                        plan: model.profile?.plan, coordinator: model.vpn)
            email = model.profile?.email ?? ""
            dirty = false
            await model.recoverSupport()
            recovering = false
        }
        .confirmationDialog(L("ui_attach_screenshots"), isPresented: $source) {
            Button(L("ios_photos")) { library = true }
            Button(L("ios_files")) { importer = true }
            Button(L("ui_cancel"), role: .cancel) {}
        }
        .photosPicker(isPresented: $library, selection: $photos, maxSelectionCount: max(1, 3 - files.count),
                      matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            Task {
                loading = true
                defer { loading = false; photos = [] }
                do {
                    var next = files
                    for item in items {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw ClientError("ATTACHMENT_REJECTED")
                        }
                        try add(data, name: nil, to: &next)
                    }
                    files = next; failure = false
                } catch { failure = true }
            }
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.png, .jpeg, .webP],
                      allowsMultipleSelection: true) { result in
            do {
                var next = files
                for url in try result.get() {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size <= 5 * 1024 * 1024 else { throw ClientError("ATTACHMENT_REJECTED") }
                    try add(Data(contentsOf: url), name: url.lastPathComponent, to: &next)
                }
                files = next; failure = false
            } catch { failure = true }
        }
    }

    private func add(_ data: Data, name: String?, to next: inout [Attachment]) throws {
        if next.contains(where: { $0.image.data == data }) { return }
        guard next.count < 3, data.count <= 5 * 1024 * 1024,
              next.reduce(data.count, { $0 + $1.image.data.count }) <= 10 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), [.jpeg, .png, .webP].contains(type),
              let mime = type.preferredMIMEType else { throw ClientError("ATTACHMENT_REJECTED") }
        let label = name ?? "📷 \(next.count + 1) · " + (type.preferredFilenameExtension ?? "").uppercased()
        next.append(Attachment(name: label, image: SupportImage(data: data, type: mime)))
    }

    @ViewBuilder private var form: some View {
        Text(L("ios_support_info")).font(PhoneStyle.font(15))
        field("subject", $subject, 120)
        field("description", $details, 4000, multiline: true)
        field("reply_email", $email, 254).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            .autocorrectionDisabled().textContentType(.emailAddress)
        Text(String(format: L("ui_selected_images_0_3_png_jpeg_webp_5_mb_each_10_mb_total"), String(files.count)))
            .font(PhoneStyle.font(14))
        Button(L("ui_attach_screenshots")) { source = true }.buttonStyle(PhoneActionStyle())
            .disabled(files.count >= 3).accessibilityIdentifier("support-attach")
        attachments
        Toggle(L("dash_diagnostics"), isOn: $diagnostics).tint(PhoneStyle.purple)
        if diagnostics {
            Text(L("ios_summary_note")).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
            DisclosureGroup(L("dash_diagnostics_preview"), isExpanded: $preview) {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: snapshot?.preview ?? "").font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize().padding(8)
                }.frame(height: 220).background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            }.tint(PhoneStyle.purple)
        }
        if bodyText.unicodeScalars.count > 4000 { Text(L("dash_description_limit")).foregroundStyle(PhoneStyle.danger) }
        Button(L("ui_send_to_support")) {
            model.submitSupport(subject: title, description: bodyText, email: address, images: files.map(\.image), diagnostics: diagnostics ? snapshot : nil)
        }.buttonStyle(PhoneActionStyle()).disabled(!valid || model.fixtures).accessibilityIdentifier("support-send")
    }

    private func field(_ key: String, _ text: Binding<String>, _ limit: Int, multiline: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L(key)).font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.secondary)
            TextField(L(key), text: text, prompt: Text(""), axis: multiline ? .vertical : .horizontal)
                .accessibilityLabel(L(key))
                .lineLimit(multiline ? 3...12 : 1...1)
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PhoneStyle.secondary.opacity(0.65)))
                .onChange(of: text.wrappedValue) { _, value in
                    if value.count > limit { text.wrappedValue = String(value.prefix(limit)) }
                }
        }
    }

    @ViewBuilder private var attachments: some View {
        if loading { ProgressView(L("dash_reading_image")) }
        if failure { Text(L("detail_0")).foregroundStyle(PhoneStyle.danger) }
        ForEach(files) { file in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.name).lineLimit(2)
                    Text(String(format: L("dash_image_ready"), (file.image.data.count + 1023) / 1024))
                        .font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
                }
                Spacer()
                Button { files.removeAll { $0.id == file.id }; failure = false } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel(L("dash_remove_image"))
            }
        }
    }

    @ViewBuilder private var receipt: some View {
        if let id = model.supportID {
            Text(String(format: L("ui_reference_0"), id.uuidString)).textSelection(.enabled)
        }
        Text(String(format: L("ui_status_0"), model.supportReceipt?.status ?? L("ui_not_yet_confirmed")))
        Text(L(model.supportReceipt?.status == "SENT" ? "ui_the_support_email_was_sent"
               : "ui_a_delivery_is_not_confirmed_until_the_server_reports_sent"))
        Button(L("ui_check_status")) { model.perform { try await model.supportStatus() } }
            .buttonStyle(PhoneActionStyle()).disabled(model.busy || recovering)
        if model.supportReceipt == nil {
            Button(L("ui_retry_original_request")) { model.retrySupport() }
                .buttonStyle(PhoneActionStyle()).disabled(model.busy || recovering)
        } else {
            Button(L("ui_new_request")) {
                model.newSupport()
                subject = ""; details = ""; files = []; email = model.profile?.email ?? ""
                diagnostics = true; preview = false; failure = false; dirty = false
            }.buttonStyle(PhoneActionStyle()).disabled(model.busy || recovering)
        }
    }
}
#endif
