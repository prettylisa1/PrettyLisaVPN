import XCTest
@testable import PrettyLisaCore

final class PhonePresentationTests: XCTestCase {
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
}
