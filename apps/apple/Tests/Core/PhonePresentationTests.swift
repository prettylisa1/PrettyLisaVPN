import XCTest
@testable import PrettyLisaCore

final class PhonePresentationTests: XCTestCase {
    func testManageOnlyAnotherActiveTV() {
        func allowed(_ platform: String, _ status: String, current: Bool = false) -> Bool {
            Device(id: UUID(), device_name: "Android TV", platform: platform, status: status,
                   created_at: "2026-01-01T00:00:00Z", last_login_at: nil, is_current: current).manageableTV
        }
        XCTAssertTrue(allowed("ANDROID_TV", "ACTIVE"))
        XCTAssertFalse(allowed("ANDROID_TV", "ACTIVE", current: true))
        XCTAssertFalse(allowed("ANDROID_TV", "PENDING"))
        XCTAssertFalse(allowed("ANDROID_TV", "REVOKED"))
        XCTAssertFalse(allowed("IOS", "ACTIVE"))
    }

    func testVersionLabels() {
        XCTAssertEqual(PhoneVersion.display("1.9.2-dev.50300835720+g3374c6f"), "1.9.2")
        XCTAssertEqual(PhoneVersion.display("0.12.0"), "0.12.0")
        XCTAssertEqual(PhoneVersion.display("12.34.56+build"), "12.34.56")
        for value in ["", "dev-abc", "1.2", "1..3", "1.2.3.4", "1.2.3 junk"] {
            XCTAssertNil(PhoneVersion.display(value))
        }
    }

    func testUnsignedArchiveUsesSignedDefaultGroupOnlyForOwnNamespace() {
        let bundle = "com.prettylisavpn.ios"
        let bare = "com.prettylisavpn.apple.shared"
        XCTAssertNil(PhoneKeychain.accessGroup(bare, bundleID: bundle))
        XCTAssertEqual(PhoneKeychain.accessGroup("TEAM." + bare, bundleID: bundle), "TEAM." + bare)
        XCTAssertEqual(PhoneKeychain.accessGroup(bare, bundleID: "other.ios"), bare)
        XCTAssertEqual(PhoneKeychain.accessGroup(bare, bundleID: nil), bare)
    }

    func testSignalBandsAndDeviceVisibility() {
        for (quality, bars) in [(0, 0), (1, 1), (33, 1), (34, 2), (66, 2), (67, 3), (100, 3)] {
            XCTAssertEqual(Country(country_code: "DE", quality: quality, available: quality > 0).signalBars, bars)
        }
        for state in ["ACTIVE", "PENDING", "REVOKED", "UNKNOWN"] {
            let device = Device(id: UUID(), device_name: "test", platform: "IOS", status: state,
                                created_at: "2026-01-01T00:00:00Z", last_login_at: nil, is_current: false)
            XCTAssertEqual(device.visibleOnPhone, ["ACTIVE", "PENDING"].contains(state))
        }
    }

    func testLegacyServiceAndCatalogGroups() throws {
        let old = try JSONDecoder().decode(TrafficService.self, from: Data(#"{"id":"a","name":"Airbnb","domains":["example.com"]}"#.utf8))
        XCTAssertEqual(old.phoneIcon, "airbnb")
        var saved = TrafficList()
        saved.services = [old]
        let top = TrafficService(id: "b", name: "Beta", domains: [], ipv4_cidrs: nil)
        let local = TrafficService(id: "c", name: "Gamma", category: "whitelist", domains: [], ipv4_cidrs: nil)
        let catalog = [top, old, local, top]
        let ru = Locale(identifier: "ru")
        let include = PhoneServices.groups(catalog, selection: saved, mode: .include, locale: ru)
        let exclude = PhoneServices.groups(catalog, selection: saved, mode: .exclude, locale: ru)
        XCTAssertEqual(include, [[old], [top], [local]])
        XCTAssertEqual(exclude, [[old], [local], [top]])
        XCTAssertEqual(saved.services, [old])
    }
}
