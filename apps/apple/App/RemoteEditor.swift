import SwiftUI
import PrettyLisaCore

#if os(iOS)
import Vision
import VisionKit
import AVFoundation

private struct Camera: UIViewControllerRepresentable {
    let finish: (String?) -> Void

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var finish: ((String?) -> Void)?
        init(_ finish: @escaping (String?) -> Void) { self.finish = finish }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in items {
                guard let text = barcode.payloadStringValue else { continue }
                scanner.stopScanning()
                finish?(text)
                finish = nil
                return
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try scanner.startScanning() } catch { finish(nil) }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
        coordinator.finish = nil
    }
}

struct TVScanner: View {
    @ObservedObject var model: AppModel
    @State private var scanning = false
    @State private var challenge: String?
    @State private var message = ""

    var body: some View {
        Button(L("tv_scan")) {
            Task {
                guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
                      DataScannerViewController.isAvailable else { message = L("tv_problem"); return }
                message = ""
                scanning = true
            }
        }
        .sheet(isPresented: $scanning) {
            Camera { raw in
                scanning = false
                guard let raw, raw.count == 83, raw.hasPrefix("PrettyLisaVPN:tv:1:"),
                      raw.suffix(64).allSatisfy({ "0123456789abcdef".contains($0) }) else {
                    message = L("tv_problem"); return
                }
                challenge = String(raw.suffix(64))
            }
        }
        if let code = challenge {
            Text(L("tv_confirm") + " · " + String(code.prefix(8))).foregroundStyle(.white)
            Button(L("ui_sign_in")) {
                challenge = nil
                Task {
                    do {
                        _ = try await model.session.request("auth/tv/approve", method: "POST",
                            body: WireJSON.encode(["challenge": code]))
                        message = L("tv_done")
                    } catch { message = L("tv_problem") }
                }
            }
            Button(L("ui_cancel")) { challenge = nil }
        }
        if !message.isEmpty { Text(message).foregroundStyle(.white) }
    }
}

private struct RemoteSection<Content: View>: View {
    let title: String
    let summary: String
    @ViewBuilder let content: () -> Content
    @State private var expanded = false

    var body: some View {
        PhoneCard {
            Button { expanded.toggle() } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(PhoneStyle.font(18, .bold))
                        Text(summary).font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.secondary)
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded { content() }
        }
    }
}

struct RemoteEditor: View {
    @ObservedObject var model: AppModel
    let device: Device
    @State private var snapshot: RemoteSnapshot?
    @State private var rules = RemoteRules(TrafficSelection(), methods: [])
    @State private var catalog: [TrafficService] = []
    @State private var error: String?
    @State private var query = ""
    @State private var discard = false
    @State private var bottom: CGFloat = .infinity
    private var dirty: Bool { snapshot?.rules != nil && snapshot?.rules != rules }
    @State private var busy = false
    private var path: String { "devices/" + device.id.uuidString.lowercased() + "/preferences" }
    private struct Change: Encodable { let revision: Int; let rules: RemoteRules }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(device.device_name).font(PhoneStyle.font(29, .bold)).foregroundStyle(PhoneStyle.card)
                    if snapshot?.rules != nil {
                        Button(L("traffic_save")) { Task { await update(save: true) } }
                            .buttonStyle(PhoneActionStyle()).disabled(!dirty || busy)
                            .accessibilityIdentifier("remote-save")
                    }
                    if busy { ProgressView().tint(PhoneStyle.mint) }
                    if let error { Text(error).foregroundStyle(PhoneStyle.card) }
                    if let snapshot, let methods = snapshot.available, snapshot.rules != nil {
                        if !dirty && error == nil {
                            Text(L(snapshot.pending == true ? "remote_wait" : "remote_applied"))
                                .font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.card)
                        }
                        controls(methods).disabled(busy)
                    } else if snapshot != nil { Text(L("remote_none")).foregroundStyle(PhoneStyle.card) }
                }
                .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
                .frame(minHeight: viewport.size.height, alignment: .top)
                .background(GeometryReader { proxy in
                    let edge = proxy.frame(in: .named("remote-scroll")).maxY
                    Color.clear.onChange(of: edge, initial: true) { _, value in bottom = value }
                })
            }
            .coordinateSpace(name: "remote-scroll")
            .scrollBounceBehavior(.always)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture().onEnded { drag in
                if drag.translation.height < -64 && bottom < viewport.size.height - 36 {
                    requestRefresh()
                }
            })
            .accessibilityAction(named: Text(L("ui_refresh"))) { requestRefresh() }
        }
        .task { await update(save: false) }
        .alert(L("remote_discard"), isPresented: $discard) {
            Button(L("ui_cancel"), role: .cancel) {}
            Button(L("ui_refresh"), role: .destructive) { Task { await update(save: false) } }
        }
    }

    private func requestRefresh() {
        guard !busy else { return }
        if dirty { discard = true } else { Task { await update(save: false) } }
    }

    private var serviceIDs: Binding<[String]> {
        rules.mode == .include ? $rules.include : $rules.exclude
    }

    private var modeName: String {
        switch rules.mode {
        case .all: return L("traffic_all_short")
        case .include: return L("traffic_include_short")
        case .exclude: return L("traffic_exclude_short")
        }
    }

    @ViewBuilder private func controls(_ methods: [String]) -> some View {
        RemoteSection(title: L("remote_mode"), summary: modeName) {
            Picker(L("remote_mode"), selection: $rules.mode) {
                Text(L("traffic_all_short")).tag(TrafficMode.all)
                Text(L("traffic_include_short")).tag(TrafficMode.include)
                Text(L("traffic_exclude_short")).tag(TrafficMode.exclude)
            }.pickerStyle(.inline).labelsHidden()
        }
        if rules.mode != .all {
            let ids = serviceIDs.wrappedValue
            RemoteSection(title: L("remote_services"), summary: L("remote_count") + " · \(ids.count)") {
                TextField(L("traffic_search"), text: $query).textFieldStyle(.roundedBorder)
                ForEach(catalog.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                    Toggle(item.name, isOn: choice(item.id, serviceIDs))
                        .disabled(ids.count >= 64 && !ids.contains(item.id))
                }
            }
        }
        RemoteSection(title: L("automatic_route"), summary: L(rules.automatic ? "remote_on" : "remote_off")) {
            Toggle(L("remote_direct"), isOn: $rules.automatic)
        }
        let selected = rules.methods.isEmpty ? methods : rules.methods
        let summary = rules.methods.isEmpty ? L("all_methods") : L("remote_count") + " · \(selected.count)"
        RemoteSection(title: L("connection_methods"), summary: summary) {
            Button(L("all_methods")) { rules.methods = [] }.disabled(rules.methods.isEmpty)
            ForEach(methods, id: \.self) { id in
                let prefix = selected.firstIndex(of: id).map { String($0 + 1) + " · " } ?? ""
                let name = id == "https_proxy" ? "HTTPS proxy" : Methods.label(id)
                Toggle(prefix + name, isOn: choice(id, $rules.methods, available: methods))
                    .disabled(selected == [id])
            }
        }
    }

    private func choice(_ id: String, _ binding: Binding<[String]>, available: [String] = []) -> Binding<Bool> {
        Binding(get: { (binding.wrappedValue.isEmpty ? available : binding.wrappedValue).contains(id) }, set: { enabled in
            var values = binding.wrappedValue.isEmpty ? available : binding.wrappedValue
            values.removeAll { $0 == id }
            if enabled { values.append(id) }
            if available.isEmpty || !values.isEmpty { binding.wrappedValue = values }
        })
    }

    private func update(save: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data: Data
            if save, let snapshot {
                _ = try rules.resolve(TrafficSelection(), catalog: catalog)
                data = try await model.session.request(path, method: "POST",
                    body: WireJSON.encode(Change(revision: snapshot.revision, rules: rules)))
            } else {
                data = try await model.session.request(path)
            }
            let next = try WireJSON.decode(RemoteSnapshot.self, from: data)
            if !save && next.rules != nil { catalog = try await model.trafficCatalog() }
            snapshot = next
            if let value = next.rules { rules = value }
            error = nil
        } catch { self.error = L(save ? "traffic_save_failed" : "remote_load_failed") }
    }
}
#endif
