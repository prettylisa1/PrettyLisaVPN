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
