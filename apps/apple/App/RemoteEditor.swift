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
    private func scan() {
        Task {
            guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable else { message = L("tv_problem"); return }
            message = ""
            scanning = true
        }
    }
    @State private var scanning = false
    @State private var challenge: TVChallenge?
    @State private var confirming = false
    @State private var approving = false
    @State private var message = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(L("ui_devices")).font(PhoneStyle.font(29, .bold, relativeTo: .largeTitle))
            Spacer()
            Button(action: scan) {
                Image(systemName: "qrcode.viewfinder").font(.system(size: 28, weight: .medium))
                    .frame(width: 48, height: 48).foregroundStyle(PhoneStyle.ink)
                    .background(PhoneStyle.mint, in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(model.fixtures || model.busy || approving)
                .accessibilityLabel(L("tv_scan")).accessibilityIdentifier("device-qr")
        }.foregroundStyle(PhoneStyle.card)
        .sheet(isPresented: $scanning, onDismiss: { confirming = challenge != nil }) {
            Camera { raw in
                challenge = raw.flatMap(TVChallenge.init)
                if challenge == nil { message = L("tv_problem") }
                scanning = false
            }
        }
        .alert("Android TV · " + (challenge?.displayCode ?? ""), isPresented: $confirming, presenting: challenge) { value in
            Button(L("ui_cancel"), role: .cancel) { challenge = nil }
            Button(L("ui_sign_in")) { approve(value) }
        } message: { _ in
            Text(L("tv_confirm"))
        }
        if approving { ProgressView().tint(PhoneStyle.card) }
        if !message.isEmpty { Text(message).foregroundStyle(PhoneStyle.card) }
    }

    private func approve(_ value: TVChallenge) {
        guard !approving, !model.fixtures, !model.deviceLimited else { return }
        challenge = nil
        approving = true
        Task {
            defer { approving = false }
            do {
                let data = try await model.session.request("auth/tv/approve", method: "POST",
                                                           body: WireJSON.encode(value))
                guard try WireJSON.decode(TVApproval.self, from: data).approved else {
                    throw ClientError("TV_NOT_APPROVED")
                }
                message = L("tv_done")
                if model.page == .devices { await model.loadPage() }
            } catch { message = L("tv_problem") }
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
    @State private var expanded = false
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
                    if let snapshot, snapshot.rules != nil {
                        if !dirty && error == nil {
                            Text(L(snapshot.pending == true ? "remote_wait" : "remote_applied"))
                                .font(PhoneStyle.font(14)).foregroundStyle(PhoneStyle.card)
                        }
                        controls.disabled(busy)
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

    private var controls: some View {
        PhoneCard {
            Picker(L("ui_what_to_protect"), selection: $rules.mode) {
                Text(L("traffic_all_short")).tag(TrafficMode.all)
                Text(L("traffic_include_short")).tag(TrafficMode.include)
                Text(L("traffic_exclude_short")).tag(TrafficMode.exclude)
            }.pickerStyle(.menu).accessibilityIdentifier("traffic-mode")
            if rules.mode != .all {
                let ids = serviceIDs.wrappedValue
                Button {
                    expanded.toggle()
                    query = ""
                } label: {
                    HStack {
                        Text(L("traffic_services"))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                }.buttonStyle(PhoneActionStyle()).accessibilityIdentifier("traffic-services")
                Text(catalog.filter { ids.contains($0.id) }.map(\.name).joined(separator: ", "))
                    .font(.caption).lineLimit(2)
                if expanded {
                    TextField(L("traffic_search"), text: $query).textFieldStyle(.roundedBorder)
                    ForEach(catalog.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                        Toggle(item.name, isOn: choice(item.id, serviceIDs))
                            .disabled(ids.count >= 64 && !ids.contains(item.id))
                    }
                }
            }
        }
        .onChange(of: rules.mode) { _, _ in expanded = false; query = "" }
    }

    private func choice(_ id: String, _ binding: Binding<[String]>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue.contains(id) }, set: { enabled in
            var values = binding.wrappedValue.filter { $0 != id }
            if enabled { values.append(id) }
            binding.wrappedValue = values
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
            expanded = false
            query = ""
            snapshot = next
            if let value = next.rules { rules = value }
            error = nil
        } catch { self.error = L(save ? "traffic_save_failed" : "remote_load_failed") }
    }
}
#endif
