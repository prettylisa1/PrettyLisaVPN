/// Physical uplink only. Installing the tunnel can change route and DNS metadata
/// without changing Wi-Fi or cellular. Never reset a working bridge for that.
public struct PhoneUplink {
    public enum Action { case keep, waitForNetwork, restart }
    private var interface: String?
    private var lost = false

    public init() {}

    public mutating func update(available: Bool, interface next: String?) -> Action {
        guard available else {
            guard !lost else { return .keep }
            lost = true
            return .waitForNetwork
        }
        let changed = next != nil && interface != nil && next != interface
        if let next { interface = next }
        let recovered = lost
        lost = false
        return recovered || changed ? .restart : .keep
    }
}
