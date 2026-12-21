import XCTest

final class AppleUITests: XCTestCase {
    func testPackagePicker() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-fixtures", "YES", "-subscription-packages-fixture", "YES", "-language", "ru"]
        app.launch()
        XCTAssertTrue(app.buttons["nav-settings"].waitForExistence(timeout: 15))
        app.buttons["nav-settings"].tap()
        app.buttons["settings-subscription"].tap()
        XCTAssertTrue(app.buttons["package-pay"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["package-pay"].isEnabled)
        capture(app, "subscription-packages")
        app.terminate()
    }

    func testPaidAndCanceledSubscriptionSummary() {
        for state in ["paid", "canceled"] {
            let app = XCUIApplication()
            app.launchArguments = ["-ui-fixtures", "YES", "-subscription-\(state)-fixture", "YES", "-language", "ru"]
            app.launch()
            XCTAssertTrue(app.buttons["nav-settings"].waitForExistence(timeout: 15))
            app.buttons["nav-settings"].tap()
            app.buttons["settings-subscription"].tap()
            let purchase = app.buttons[state == "paid" ? "продлить" : "купить"]
            XCTAssertTrue(purchase.waitForExistence(timeout: 5))
            XCTAssertFalse(purchase.isEnabled) // Fixture mode cannot create payments.
            XCTAssertTrue(app.staticTexts["осталось дней"].exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2030'")).firstMatch.exists)
            XCTAssertEqual(app.buttons["отменить подписку"].exists, state == "paid")
            XCTAssertFalse(app.buttons["изменить подписку"].exists)
            capture(app, "subscription-\(state)")
            app.terminate()
        }
    }

    func testAutomaticRouteOptOutSurvivesRestart() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-fixtures", "YES", "-simulate-vpn", "YES", "-language", "ru"]
        app.launch()
        func openAdvanced() {
            XCTAssertTrue(app.buttons["nav-settings"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.switches["automatic-route"].exists)
            app.buttons["nav-settings"].tap()
            XCTAssertTrue(app.buttons["settings-advanced"].waitForExistence(timeout: 5))
            app.buttons["settings-advanced"].tap()
        }
        openAdvanced()
        let setting = app.switches["automatic-route"]
        XCTAssertTrue(setting.waitForExistence(timeout: 15))
        for _ in 0..<4 { if !setting.isHittable { app.swipeUp() } }
        XCTAssertEqual(setting.value as? String, "1")
        capture(app, "automatic-route-default")
        // Form exposes the whole row as a Switch; its trailing control handles taps.
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: setting)
        waitForExpectations(timeout: 5)
        app.terminate(); app.launch()
        openAdvanced()
        XCTAssertTrue(setting.waitForExistence(timeout: 15))
        for _ in 0..<4 { if !setting.isHittable { app.swipeUp() } }
        XCTAssertEqual(setting.value as? String, "0")
        capture(app, "automatic-route-off")
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: setting)
        waitForExpectations(timeout: 5)
        app.terminate()
    }
    func testAccountMessagePopups() {
        // A second cold Simulator can take longer to launch Safari than the
        // link-handoff assertion allows. Prepare the external application first;
        // the actual link must still bring it back to the foreground below.
        let browser = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        browser.launch()
        XCTAssertTrue(browser.wait(for: .runningForeground, timeout: 45))
        for mode in ["once", "repeat", "mandatory"] {
            let app = XCUIApplication()
            app.launchArguments = ["-ui-fixtures", "YES", "-message-fixture", "YES", "-language", "ru"]
            if mode != "once" { app.launchArguments += ["-\(mode)-message", "YES"] }
            app.launch()
            XCTAssertTrue(app.staticTexts["message-title"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["message-link-0"].exists)
            capture(app, "message-\(mode)")
            XCTAssertFalse(app.buttons["message-later"].exists)
            if mode == "mandatory" {
                XCTAssertFalse(app.buttons["message-ack"].exists)
                app.swipeDown(); XCTAssertTrue(app.staticTexts["message-title"].exists)
                app.buttons["message-link-0"].tap()
                XCTAssertTrue(browser.wait(for: .runningForeground, timeout: 45))
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
                XCTAssertTrue(app.buttons["message-ack"].waitForExistence(timeout: 10))
                capture(app, "message-link-opened")
                browser.terminate()
                app.activate()
            }
            app.buttons["message-ack"].tap()
            XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["message-title"].exists)
            if mode != "once" {
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["message-title"].waitForExistence(timeout: 15))
                XCTAssertEqual(app.buttons["message-ack"].exists, mode == "repeat")
            }
            app.terminate()
        }
    }
    func testPendingDeviceCabinet() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-fixtures", "YES", "-device-limit-fixture", "YES", "-language", "ru"]
        app.launch()
        XCTAssertTrue(app.buttons["limit-manage-devices"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["limit-connect"].isEnabled)
        XCTAssertFalse(app.buttons["nav-about"].isEnabled)
        XCTAssertTrue(app.buttons["limit-logout"].isHittable)
        XCTAssertTrue(app.buttons["limit-forget"].isHittable)
        capture(app, "device-limit-cabinet")
        app.buttons["limit-manage-devices"].tap()
        XCTAssertTrue(app.staticTexts["iPhone Preview"].waitForExistence(timeout: 5))
        capture(app, "device-limit-devices")
        app.terminate()
    }
    func testSimulatorClearlyLabelsSimulation() {
        for theme in ["light", "dark"] { reviewSimulation(theme: theme) }
    }
    private func reviewSimulation(theme: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-fixtures", "YES", "-simulate-vpn", "YES", "-AppleLanguages", "(ru)", "-theme", theme]
        app.launch()
        XCTAssertTrue(app.staticTexts["simulation-banner"].waitForExistence(timeout: 15))
        if !app.buttons["connect"].isHittable {
            let home = app.descendants(matching: .any)["nav-home"].firstMatch
            XCTAssertTrue(home.waitForExistence(timeout: 10)); home.tap()
        }
        let status = app.staticTexts["vpn-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let disconnected = status.label
        app.buttons["connect"].tap()
        XCTAssertTrue(app.buttons["disconnect"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(status.label, disconnected)
        XCTAssertTrue(app.staticTexts["simulation-banner"].exists)
        app.buttons["disconnect"].tap()
        expectation(for: NSPredicate(format: "label == %@", disconnected), evaluatedWith: status)
        waitForExpectations(timeout: 5)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "simulator-\(theme)-explicit-fixture"; shot.lifetime = .keepAlways; add(shot)
        app.terminate()
    }
    func testReferenceNavigationAndScreens() {
        for theme in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["-ui-fixtures", "YES", "-AppleLanguages", "(ru)", "-language", "ru", "-theme", theme]
            app.launch()
            XCTAssertTrue(app.buttons["nav-settings"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["simulation-banner"].exists)
            XCTAssertFalse(app.buttons["routing-policy"].exists)
            XCTAssertTrue(app.staticTexts["что защищаем"].exists)
            capture(app, "reference-home-\(theme)")
            app.buttons["connect"].tap()
            XCTAssertTrue(app.staticTexts["FIXTURE_NO_VPN"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["disconnect"].exists)
            app.buttons["закрыть"].tap()
            app.buttons["nav-settings"].tap()
            XCTAssertTrue(app.buttons["settings-devices"].waitForExistence(timeout: 5))
            capture(app, "reference-settings-\(theme)")
            app.buttons["settings-subscription"].tap()
            let portal = app.buttons["купить"]
            XCTAssertTrue(portal.waitForExistence(timeout: 5))
            XCTAssertFalse(portal.isEnabled) // Fixtures never open a real payment page.
            XCTAssertFalse(app.staticTexts["billing_method_title"].exists)
            XCTAssertFalse(app.staticTexts["billing_portal_hint"].exists)
            XCTAssertFalse(app.buttons["изменить подписку"].exists)
            capture(app, "reference-subscription-\(theme)")
            app.buttons["nav-back"].tap()
            app.buttons["settings-devices"].tap()
            XCTAssertTrue(app.staticTexts["iPhone Preview"].waitForExistence(timeout: 5))
            capture(app, "reference-devices-\(theme)")
            XCTAssertTrue(app.buttons["device-qr"].exists)
            let revokeButtons = app.buttons.matching(identifier: "device-revoke")
            XCTAssertEqual(revokeButtons.count, 2)
            for button in revokeButtons.allElementsBoundByIndex { XCTAssertFalse(button.isEnabled) }
            app.buttons["nav-back"].tap()
            app.buttons["settings-advanced"].tap()
            let randomize = app.buttons["randomize-methods"]
            XCTAssertTrue(randomize.waitForExistence(timeout: 5))
            let initialOrder = app.switches.allElementsBoundByIndex.map { $0.label }
            randomize.tap()
            XCTAssertEqual(initialOrder, app.switches.allElementsBoundByIndex.map { $0.label })
            XCTAssertTrue(app.buttons["save-methods"].isEnabled)
            // Form instantiates only nearby switches. Compare the full accessible
            // selection as changes may be entirely below the visible rows.
            let selection = randomize.value as? String
            XCTAssertFalse(selection?.isEmpty ?? true)
            randomize.tap()
            XCTAssertNotEqual(randomize.value as? String, selection)
            XCTAssertEqual(initialOrder, app.switches.allElementsBoundByIndex.map { $0.label })
            capture(app, "reference-random-methods-\(theme)")
            app.buttons["nav-back"].tap()
            app.buttons["nav-about"].tap()
            XCTAssertTrue(app.buttons["about-support"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["about-document-terms"].exists)
            capture(app, "reference-about-\(theme)")
            let faq = app.buttons["faq-select"]
            XCTAssertTrue(faq.waitForExistence(timeout: 5))
            faq.tap()
            let premiumFAQ = app.buttons.matching(NSPredicate(format: "label CONTAINS 'PREMIUM'")).firstMatch
            XCTAssertTrue(premiumFAQ.waitForExistence(timeout: 5))
            premiumFAQ.tap()
            XCTAssertTrue(faq.label.contains("PREMIUM"))
            capture(app, "reference-faq-premium-\(theme)")
            for _ in 0..<3 where !app.buttons["about-support"].isHittable { app.swipeUp() }
            app.buttons["about-support"].tap()
            XCTAssertTrue(app.textFields["тема"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["support-attach"].exists)
            XCTAssertFalse(app.buttons["support-send"].isEnabled)
            if theme == "light" { capture(app, "reference-support-light") }
            app.buttons["nav-back"].tap()
            app.buttons["nav-home"].tap()
            XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        XCTAssertTrue(app.staticTexts["component-versions"].waitForExistence(timeout: 5))
        // Exercise foreground restoration and force the simulator to composite
        // persistent chrome too, rather than capturing a navigation damage frame.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.staticTexts["component-versions"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    func testLoginLanguageChangesInPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ru)"]
        app.launch()
        let heading = app.staticTexts["login-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 15))
        XCTAssertEqual(heading.label, "вход по email")
        app.buttons["language-picker"].tap()
        let english = app.buttons["English"].firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 5))
        english.tap()
        let translated = NSPredicate(format: "label == %@", "sign in by email")
        expectation(for: translated, evaluatedWith: heading)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.buttons["auth-submit"].label, "continue")
        app.buttons["auth-submit"].tap()
        XCTAssertTrue(app.staticTexts["enter a valid email."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session-recovery"].exists)
        app.buttons["language-picker"].tap()
        app.buttons["Русский"].firstMatch.tap()
        app.terminate()
    }

    func testDefaultLaunchShowsRealOTPForm() {
        for theme in ["light", "dark"] {
            let app = XCUIApplication(); app.launchArguments = ["-theme", theme]; app.launch()
            XCTAssertTrue(app.textFields["email"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["simulation-banner"].exists)
            XCTAssertFalse(app.staticTexts["SECURE_STORAGE_UNAVAILABLE"].exists)
            XCTAssertFalse(app.buttons["session-recovery"].exists)
            #if os(iOS)
            XCTAssertFalse(app.buttons["login-disconnect"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["login-website"].firstMatch.exists)
            #endif
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "real-api-login-\(theme)-no-vpn-proof"; shot.lifetime = .keepAlways; add(shot)
            app.terminate()
        }
    }
}
