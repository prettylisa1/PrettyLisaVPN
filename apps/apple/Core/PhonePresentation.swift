import Foundation

public enum PhoneVersion {
    public static func display(_ value: String) -> String? {
        let core = value.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber }
        }) else { return nil }
        return String(core)
    }
}

public enum PhoneKeychain {
    // When CI compiles without signing, the plist has no AppIdentifierPrefix.
    // Only the exact bare group may use the default provided by the signature.
    public static func accessGroup(_ configured: String, bundleID: String?) -> String? {
        guard let bundleID, bundleID.hasSuffix(".ios") else { return configured }
        let prefix = String(bundleID.dropLast(".ios".count))
        return configured == prefix + ".apple.shared" ? nil : configured
    }
}

public struct PhoneResend: Sendable {
    private let deadline: ContinuousClock.Instant

    public init(sentAt: ContinuousClock.Instant = .now) {
        deadline = sentAt.advanced(by: .seconds(60))
    }

    public func remaining(at now: ContinuousClock.Instant = .now) -> Int {
        guard now < deadline else { return 0 }
        let interval = now.duration(to: deadline).components
        return min(60, Int(interval.seconds) + (interval.attoseconds > 0 ? 1 : 0))
    }
}

public enum PhonePlan {
    public static func label(_ plan: String) -> String {
        switch plan {
        case "PREMIUM": return "PREMIUM ⭐"
        case "PLATINUM": return "PLATINUM 💎"
        case "FREE": return "FREE 🕊️"
        default: return plan
        }
    }
}

extension Device {
    public var manageableTV: Bool { status == "ACTIVE" && !is_current && platform == "ANDROID_TV" }
    public var visibleOnPhone: Bool { status == "ACTIVE" || status == "PENDING" }
}

extension Country {
    public var signalBars: Int { quality > 66 ? 3 : quality > 33 ? 2 : quality > 0 ? 1 : 0 }
}

extension TrafficService {
    public var phoneIcon: String {
        let fallback = name.lowercased().replacingOccurrences(of: " ", with: "-")
        return icon ?? slug ?? fallback
    }
}

public enum PhoneServices {
    public static func groups(_ catalog: [TrafficService], selection: TrafficList,
                              mode: TrafficMode, locale: Locale) -> [[TrafficService]] {
        var seen = Set<String>()
        let all = (catalog + selection.services).filter { seen.insert($0.id).inserted }.sorted {
            let order = $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let category = mode == .exclude && locale.language.languageCode?.identifier == "ru" ? "whitelist" : "popular"
        let top = all.filter { ($0.category ?? "popular") == category }
            .sorted { ($0.popularity_rank ?? 1001) < ($1.popularity_rank ?? 1001) }.prefix(10)
        let selected = Set(selection.services.map(\.id))
        let popular = Set(top.map(\.id))
        return [all.filter { selected.contains($0.id) }, top.filter { !selected.contains($0.id) },
                all.filter { !selected.contains($0.id) && !popular.contains($0.id) }]
    }
}
