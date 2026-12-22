import Foundation

/// A timeout, a later refresh or leaving the page invalidates an older response.
public struct PhonePageLoad {
    private var active: UUID?
    public private(set) var waiting = true
    public private(set) var failed = false
    public init() {}
    public mutating func begin() -> UUID {
        let id = UUID()
        active = id
        waiting = true
        failed = false
        return id
    }
    public mutating func finish(_ id: UUID, failed: Bool = false) -> Bool {
        guard active == id else { return false }
        active = nil
        waiting = false
        self.failed = failed
        return true
    }
}
