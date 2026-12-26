import SwiftUI
import PrettyLisaCore

struct TrafficRoutingView: View {
    @ObservedObject var model: AppModel
    @State private var editing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { modeSelector }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) { modeSelector }
            }
            if model.traffic.mode == .all {
                Text(L("traffic_description_all")).font(PhoneStyle.font(12)).foregroundStyle(PhoneStyle.secondary)
            } else {
                Text(L("traffic_selected_label")).font(PhoneStyle.font(15))
                ServiceStrip(list: model.traffic.mode == .include ? model.traffic.include : model.traffic.exclude)
                Button(L("traffic_services")) { editing = true }
                    .buttonStyle(PhoneActionStyle()).accessibilityIdentifier("traffic-services")
            }
            #else
            modePicker
            if model.traffic.mode != .all {
                Button(L("traffic_services")) { editing = true }.accessibilityIdentifier("traffic-services")
                let list = model.traffic.mode == .include ? model.traffic.include : model.traffic.exclude
                Text((list.services.map(\.name) + list.masks).joined(separator: ", ")).font(.caption)
            }
            #endif
        }.disabled(model.busy || model.deviceLimited)
            #if os(iOS)
            .task(id: model.profile?.id) { await model.seedTrafficIfNeeded() }
            #endif
            .sheet(isPresented: $editing) {
                TrafficEditor(model: model, draft: model.traffic)
                    #if os(iOS)
                    .foregroundStyle(PhoneStyle.ink).tint(PhoneStyle.purple)
                    .background(PhoneStyle.card.ignoresSafeArea())
                    .environment(\.colorScheme, .light).presentationBackground(PhoneStyle.card)
                    #endif
            }
    }
    #if os(iOS)
    @ViewBuilder private var modeSelector: some View {
        Text(L("ui_what_to_protect")).font(PhoneStyle.font(17, .bold))
        modePicker.labelsHidden().pickerStyle(.menu).tint(PhoneStyle.purple)
    }
    #endif
    private var modePicker: some View {
        Picker(L("ui_what_to_protect"), selection: Binding(get: { model.traffic.mode }, set: { mode in
            guard mode != model.traffic.mode else { return }
            var next = model.traffic; next.mode = mode; model.saveTraffic(next)
        })) {
            Text(L("traffic_all_short")).tag(TrafficMode.all)
            Text(L("traffic_include_short")).tag(TrafficMode.include)
            Text(L("traffic_exclude_short")).tag(TrafficMode.exclude)
        }.accessibilityIdentifier("traffic-mode")
    }
}

struct AutomaticRouteSettingView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Toggle(L("automatic_route"), isOn: Binding(get: { model.traffic.automatic_route }, set: { enabled in
            var next = model.traffic; next.automatic_route = enabled; model.saveTraffic(next)
        })).accessibilityIdentifier("automatic-route").disabled(model.busy || model.deviceLimited)
        Text(L("automatic_route_description")).font(.caption).foregroundStyle(.secondary)
    }
}

private struct TrafficEditor: View {
    @ObservedObject var model: AppModel
    @State private var draft: TrafficSelection
    @State private var saved: TrafficList

    init(model: AppModel, draft: TrafficSelection) {
        self.model = model
        _draft = State(initialValue: draft)
        _saved = State(initialValue: draft.mode == .exclude ? draft.exclude : draft.include)
    }
    @State private var catalog: [TrafficService] = []
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var adding = false
    @State private var input = ""
    @State private var invalid = false
    @State private var loading = true
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    private var list: TrafficList { draft.mode == .exclude ? draft.exclude : draft.include }
    private func update(_ list: TrafficList) {
        if draft.mode == .exclude { draft.exclude = list } else { draft.include = list }
    }
    private func toggle(_ service: TrafficService) -> Binding<Bool> {
        Binding(get: { list.services.contains { $0.id == service.id } }, set: { enabled in
            var next = list
            next.services.removeAll { $0.id == service.id }
            if enabled { next.services.append(service) }
            update(next)
        })
    }

    @ViewBuilder private var maskEntry: some View {
        TextField("example.com / *.example.com", text: $input).textFieldStyle(.roundedBorder)
        Button(L("traffic_add")) {
            do {
                let mask = try TrafficSelection.normalizeMask(input)
                var next = list
                if !next.masks.contains(mask) { next.masks.append(mask) }
                var candidate = draft
                if draft.mode == .exclude { candidate.exclude = next } else { candidate.include = next }
                _ = try candidate.policy()
                draft = candidate; input = ""; invalid = false; adding = false
            } catch { invalid = true }
        }
    }

    #if os(iOS)
    private var choices: some View {
        let groups = PhoneServices.groups(catalog, selection: saved, mode: draft.mode, locale: locale)
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let titles = [L("traffic_selected"), L("traffic_top"), L("traffic_all_services")]
        return ForEach(groups.indices, id: \.self) { i in
            let rows = groups[i].filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            if !rows.isEmpty {
                Text(titles[i]).font(PhoneStyle.font(14, .semibold)).foregroundStyle(PhoneStyle.secondary)
                ForEach(rows) { service in
                    Toggle(isOn: toggle(service)) {
                        HStack(spacing: 10) {
                            ServiceMark(icon: service.phoneIcon, size: 26)
                            Text(service.name).font(PhoneStyle.font()).foregroundStyle(PhoneStyle.ink)
                        }
                    }.frame(minHeight: 44).tint(PhoneStyle.purple)
                        .disabled(list.services.count >= 64 && !list.services.contains { $0.id == service.id })
                }
            }
        }
    }
    #endif

    private func load() async {
        loading = true; failed = false
        do {
            catalog = try await model.trafficCatalog()
            var next = list
            next.services = next.services.map { old in catalog.first { $0.id == old.id } ?? old }
            update(next)
        } catch { failed = true }
        loading = false
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("traffic_services")).font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView() }
                    if failed { Button(L("ui_retry")) { Task { await load() } } }
                    #if os(iOS)
                    TextField(L("traffic_search"), text: $query).textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled().accessibilityIdentifier("service-search")
                    Button("＋ " + L("traffic_add_service")) { adding.toggle(); invalid = false }
                        .buttonStyle(PhoneActionStyle())
                    if adding { maskEntry }
                    choices
                    #else
                    ForEach(catalog + list.services.filter { saved in !catalog.contains { $0.id == saved.id } }) { service in
                        Toggle(service.name, isOn: toggle(service))
                    }
                    #endif
                    ForEach(list.masks, id: \.self) { mask in
                        HStack { Text(mask); Spacer(); Button(L("traffic_remove")) { var next = list; next.masks.removeAll { $0 == mask }; update(next) } }
                    }
                    #if !os(iOS)
                    maskEntry
                    #endif
                    if invalid { Text(L("traffic_mask_invalid")).foregroundStyle(.red) }
                }
            }
            HStack {
                Button(L("ui_close")) { dismiss() }
                Spacer()
                Button(L("traffic_save")) {
                    do { _ = try draft.policy(); model.saveTraffic(draft, editedServices: true); dismiss() }
                    catch { invalid = true }
                }.buttonStyle(.borderedProminent)
                    #if os(iOS)
                    .foregroundStyle(.white)
                    #endif
            }
        }.padding(24).frame(minWidth: 300, minHeight: 400).task { await load() }
    }
}

#if os(iOS)
struct ServiceMark: View {
    let icon: String
    let size: CGFloat

    static func logo(_ icon: String) -> UIImage? {
        guard icon.range(of: "^[a-z][a-z0-9-]{0,39}$", options: .regularExpression) != nil else { return nil }
        return UIImage(named: "service_" + icon.replacingOccurrences(of: "-", with: "_"))
    }
    private static let badges: [String: (String, UInt32)] = [
        "linkedin": ("in", 0x0A66C2), "max": ("M", 0x5B51D8), "yandex": ("Я", 0xFC3F1D),
        "ozon": ("O", 0x005BFF), "wildberries": ("WB", 0xCB11AB), "gosuslugi": ("ГУ", 0x0D4CD3),
        "rutube": ("R", 0x100943), "dzen": ("Д", 0x2C3036), "amazon": ("a", 0x232F3E),
        "chatgpt": ("AI", 0x107F65), "bing": ("B", 0x00788B), "canva": ("C", 0x007995)
    ]
    var body: some View {
        Group {
            if let image = Self.logo(icon) {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
            } else if let (label, rgb) = Self.badges[icon] {
                Text(verbatim: label).font(.system(size: size * 0.48, weight: .bold)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                                      blue: Double(rgb & 255) / 255), in: RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "globe").resizable().foregroundStyle(PhoneStyle.secondary)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct ServiceStrip: View {
    let list: TrafficList
    var body: some View {
        let logos = list.services.filter { ServiceMark.logo($0.phoneIcon) != nil }
        let rest = list.services.filter { ServiceMark.logo($0.phoneIcon) == nil }
        let icons = (logos + rest).map(\.phoneIcon) + list.masks.map { _ in "website" }
        return GeometryReader { bounds in
            let slots = max(1, Int((bounds.size.width + 4) / 24))
            HStack(spacing: 4) {
                ForEach(0..<min(icons.count, icons.count > slots ? slots - 1 : slots), id: \.self) { i in
                    ServiceMark(icon: icons[i], size: 20)
                }
                if icons.count > slots { Image(systemName: "ellipsis").foregroundStyle(PhoneStyle.secondary) }
            }
        }.frame(height: 20).accessibilityElement(children: .ignore)
            .accessibilityLabel((list.services.map(\.name) + list.masks).joined(separator: ", "))
    }
}
#endif
