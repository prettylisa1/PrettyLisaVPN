import XCTest
@testable import PrettyLisaCore

final class PhonePreferencesTests: XCTestCase {
    private let include = ["youtube", "telegram"]
    private let exclude = ["vk", "gosuslugi", "dzen", "ok", "mail", "yandex", "max", "ozon", "rutube", "wildberries"]
    private var catalog: [TrafficService] {
        (include + exclude).reversed().map {
            TrafficService(id: UUID().uuidString, name: $0, slug: $0, domains: ["example.com"], ipv4_cidrs: [])
        }
    }

    func testDefaultsRequireFullCatalogAndDoNotReseedAnExplicitClear() throws {
        let all = catalog
        XCTAssertThrowsError(try TrafficSelection().seededForPhone(from: Array(all.dropLast())))
        var saved = try TrafficSelection().seededForPhone(from: all)
        XCTAssertEqual(saved.include.services.compactMap(\.slug), include)
        XCTAssertEqual(saved.exclude.services.compactMap(\.slug), exclude)
        saved.include = TrafficList(); saved.exclude = TrafficList()
        let decoded = try JSONDecoder().decode(TrafficSelection.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(try decoded.seededForPhone(from: all), saved)
        var legacy = TrafficSelection()
        legacy.exclude.masks = ["private.example"]
        XCTAssertEqual(try legacy.seededForPhone(from: all), legacy)
    }

    func testOldSettingsMigrateOnlyToRestoredOwner() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PhoneTrafficStore(owner: UUID(), defaults: defaults)
        let second = PhoneTrafficStore(owner: UUID(), defaults: defaults)
        var legacy = TrafficSelection()
        legacy.include.services = [catalog[0]]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "traffic:v1")
        XCTAssertEqual(try first.load(restoring: true), legacy)
        XCTAssertTrue(try second.load(restoring: true).needsPhoneDefaults)
        XCTAssertEqual(try first.load(restoring: false), legacy)
    }

    func testDraftOrderOnlyChangesOnSave() {
        var methods = PhoneMethodDraft(saved: ["sstp"])
        let rows = methods.order
        methods.set("sstp", enabled: false)
        XCTAssertEqual(methods.selected, ["sstp"])
        methods.set("wireguard", enabled: true)
        methods.set("sstp", enabled: false)
        XCTAssertEqual(methods.order, rows)
        XCTAssertEqual(PhoneMethodDraft(saved: methods.selected).order.first, "wireguard")
        for _ in 0..<100 {
            let previous = Set(methods.selected)
            methods.randomize()
            XCTAssertNotEqual(Set(methods.selected), previous)
            XCTAssertEqual(methods.order, rows)
            XCTAssertFalse(methods.selected.isEmpty)
        }
    }

    func testServiceGroupsStayInSavedOrderWhileEditing() {
        let all = catalog
        var saved = TrafficList()
        saved.services = [all[0]]
        var draft = saved
        draft.services = [all[1]]
        func groups(_ selection: TrafficList) -> [TrafficService] {
            PhoneServices.groups(all, selection: selection, mode: .include, locale: Locale(identifier: "en"))[0]
        }
        XCTAssertEqual(groups(saved), [all[0]])
        XCTAssertEqual(groups(draft), [all[1]])
    }

    func testTVCodeOnlyAcceptsExactChallengeAndOnlyDisplaysPrefix() throws {
        let value = String(repeating: "abc01234", count: 8)
        let raw = "PrettyLisaVPN:tv:1:" + value
        let challenge = try XCTUnwrap(TVChallenge(raw))
        XCTAssertEqual(challenge.displayCode, "abc01234")
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: JSONEncoder().encode(challenge)), ["challenge": value])
        for invalid in [raw + "0", String(raw.dropLast()), raw.uppercased(), value, raw + "\n"] {
            XCTAssertNil(TVChallenge(invalid))
        }
        XCTAssertFalse(try JSONDecoder().decode(TVApproval.self, from: Data(#"{"approved":false}"#.utf8)).approved)
    }

    func testSupportInput() {
        XCTAssertTrue(PhoneSupportInput.valid(subject: "Example", description: "Test", email: "a@example.com"))
        XCTAssertFalse(PhoneSupportInput.valid(subject: " ", description: "Test", email: "a@example.com"))
        XCTAssertFalse(PhoneSupportInput.valid(subject: "Example", description: "Test", email: "a@"))
        XCTAssertFalse(PhoneSupportInput.valid(subject: "Example", description: String(repeating: "a", count: 4001), email: "a@example.com"))
    }
}
