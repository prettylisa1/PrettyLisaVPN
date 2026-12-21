import Foundation

extension TrafficSelection {
    public var needsPhoneDefaults: Bool {
        phoneServicesSaved != true && include == TrafficList() && exclude == TrafficList()
    }

    public func seededForPhone(from catalog: [TrafficService]) throws -> TrafficSelection {
        guard needsPhoneDefaults else { return self }
        func resolve(_ slugs: [String]) throws -> [TrafficService] {
            try slugs.map { slug in
                guard let service = catalog.first(where: { $0.slug == slug }) else {
                    throw ClientError("INVALID_RESPONSE")
                }
                return service
            }
        }
        var result = self
        result.include.services = try resolve(["youtube", "telegram"])
        result.exclude.services = try resolve(["vk", "gosuslugi", "dzen", "ok", "mail", "yandex",
                                               "max", "ozon", "rutube", "wildberries"])
        result.phoneServicesSaved = true
        _ = try result.policy()
        return result
    }
}

public struct PhoneTrafficStore {
    private let defaults: UserDefaults
    private let key: String

    public init(owner: UUID, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "traffic:v2:" + owner.uuidString
    }

    public func save(_ selection: TrafficSelection) throws {
        _ = try selection.policy()
        defaults.set(try JSONEncoder().encode(selection), forKey: key)
    }

    public func load(restoring: Bool) throws -> TrafficSelection {
        if let data = defaults.data(forKey: key) {
            let value = try JSONDecoder().decode(TrafficSelection.self, from: data)
            _ = try value.policy()
            return value
        }
        let legacy = "traffic:v1"
        // An unowned pre-upgrade selection may only follow the existing login.
        if !restoring { defaults.set(true, forKey: "traffic:legacyUnclaimed") }
        guard restoring, !defaults.bool(forKey: "traffic:legacyUnclaimed"),
              let data = defaults.data(forKey: legacy) else { return TrafficSelection() }
        let value = try JSONDecoder().decode(TrafficSelection.self, from: data)
        try save(value)
        defaults.removeObject(forKey: legacy)
        return value
    }
}

public struct PhoneMethodDraft {
    public private(set) var order: [String]
    public private(set) var selected: [String]

    public init(saved: [String]) {
        selected = saved
        order = saved + Methods.all.filter { !saved.contains($0) }
    }

    public mutating func set(_ method: String, enabled: Bool) {
        guard order.contains(method), enabled != selected.contains(method) else { return }
        if enabled { selected.append(method) }
        else if selected.count > 1 { selected.removeAll { $0 == method } }
    }

    public mutating func randomize() {
        var next = Methods.randomSelection(current: selected)
        if Set(next) == Set(selected) {
            if next.count > 1 { next.removeLast() }
            else if let other = order.first(where: { !next.contains($0) }) { next.append(other) }
        }
        selected = next
    }
}

public struct TVChallenge: Encodable, Sendable {
    private let challenge: String
    public var displayCode: String { String(challenge.prefix(8)) }
    public init?(_ raw: String) {
        let prefix = "PrettyLisaVPN:tv:1:"
        guard raw.hasPrefix(prefix) else { return nil }
        let value = String(raw.dropFirst(prefix.count))
        guard value.utf8.count == 64, value.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        challenge = value
    }
}

public struct TVApproval: Decodable, Sendable {
    public let approved: Bool
}

public enum PhoneSupportInput {
    public static func valid(subject: String, description: String, email: String) -> Bool {
        (1...120).contains(subject.unicodeScalars.count) && (1...4000).contains(description.unicodeScalars.count)
            && !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && email.utf8.count <= 254
            && email.range(of: #"^[^\s@]+@[^\s@.]+(?:\.[^\s@.]+)+$"#, options: .regularExpression) != nil
    }
}
