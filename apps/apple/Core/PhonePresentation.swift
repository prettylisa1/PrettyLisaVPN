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
