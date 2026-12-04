import XCTest

/// EDGE_CASES.md device checks on a simulator with a real test library already unlocked ("Lelvo QA"). Skipped unless
/// `QA_DIR` is set. Results are in the app's log ("QA: …" lines) and the screenshots attached here.
///   testLivePhotoAndVideoDateRoundTrip   P3 + P6: back up a new Live Photo and a dated video, save both back, compare
///   testOfflineMidBackup                 A1/A2: every send fails for 40 s mid-run, like airplane mode; the run waits
final class EdgeCaseQATests: XCTestCase {
    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["QA_DIR"] != nil else { throw XCTSkip("QA only") }
        continueAfterFailure = false
    }

    /// Signs this simulator into a new account on Telegram's test servers (`-telegramTestDC`, Debug only; no real
    /// account, no SMS: the code for 99966 X YYYY is X five times; `QA_TEST_DC` picks X, default 1) and makes an encrypted library. Run once before the others.
    func testSetUpOnTestServers() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-telegramTestDC", "-QAPlainFields", "-autoBackup", "NO"]
        app.launch()
        let start = app.buttons["Get started"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        start.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<6 where app.buttons["Continue"].waitForExistence(timeout: 4) {
            app.buttons["Continue"].tap()
            let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Allow Full Access' OR label CONTAINS 'All Photos'")).firstMatch
            if allow.waitForExistence(timeout: 2) { allow.tap() }
        }
        if app.buttons["Start using Lelvo"].waitForExistence(timeout: 4) { app.buttons["Start using Lelvo"].tap() }
        XCTAssertTrue(app.buttons["turnOnBackup"].waitForExistence(timeout: 15))
        app.chooseTelegram()
        let phone = app.textFields["Phone number"]
        XCTAssertTrue(phone.waitForExistence(timeout: 20))
        let dial = app.textFields["Country code"]
        dial.waitUntilHittable()
        dial.tap()
        dial.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "999")
        phone.tap()
        let server = ProcessInfo.processInfo.environment["QA_TEST_DC"] ?? "1"
        phone.typeText("66" + server + String(format: "%04d", Int.random(in: 0..<10_000)))
        shot("test-phone")
        app.buttons["Continue"].tap()
        let code = app.textFields["Login code"]
        XCTAssertTrue(code.waitForExistence(timeout: 60), "Telegram's test server should ask for the code")
        code.tap()
        code.typeText(String(repeating: server, count: 5))
        let newLibrary = app.buttons["Start a new library instead"], name = app.textFields["Library name"]
        _ = newLibrary.waitForExistence(timeout: 60) || name.waitForExistence(timeout: 1)
        shot("test-library-step")
        if newLibrary.exists { newLibrary.tap() }
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + "QA Edge")
        let pass = "made up passphrase for QA"
        for field in [app.secureTextFields["Passphrase (10+ characters)"], app.secureTextFields["Repeat passphrase"]] {
            field.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
            sleep(1)
            if app.buttons["Not Now"].exists { app.buttons["Not Now"].tap(); field.tap() }
            app.typeText(pass)
        }
        app.buttons["I understand. I'll keep both safe."].tap()
        app.buttons["Create library"].tap()
        XCTAssertTrue(app.buttons["I've saved it"].waitForExistence(timeout: 120), "The recovery key should be shown once")
        app.buttons["I've saved it"].tap()
        sleep(5)
        for label in ["Not now", "Continue", "Done", "Start using Lelvo"] where app.buttons[label].waitForExistence(timeout: 3) { app.buttons[label].tap() }
        shot("test-library-ready")
    }

    func testLivePhotoAndVideoDateRoundTrip() throws {
        let app = launch(["-QAMakeMedia"])
        sleep(12)
        backUpNowAndWait(app, label: "p3")
        app.terminate()
        let again = launch(["-QARoundTripNewest", "2"])
        sleep(90)
        shot("p3-after-round-trip")
        again.terminate()
    }

    func testOfflineMidBackup() throws {
        let app = launch(["-QAMakeMedia", "-QAOfflineFor", "1", "40"])
        sleep(12)
        backUpNowAndWait(app, label: "offline")
        app.terminate()
    }

    // MARK: - Helpers

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args + ["-telegramTestDC", "-autoBackup", "NO"]
        app.launch()
        // The five intro pages, if this install hasn't seen them yet.
        if app.buttons["Get started"].waitForExistence(timeout: 8) {
            app.buttons["Get started"].tap()
            for _ in 0..<6 where app.buttons["Continue"].waitForExistence(timeout: 4) { app.buttons["Continue"].tap() }
            if app.buttons["Start using Lelvo"].waitForExistence(timeout: 4) { app.buttons["Start using Lelvo"].tap() }
        }
        for label in ["Not now", "Continue", "Done"] where app.buttons[label].waitForExistence(timeout: 3) { app.buttons[label].tap() }
        return app
    }

    private func backUpNowAndWait(_ app: XCUIApplication, label: String) {
        let tab = app.buttons["Backup"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        tab.tap()
        shot("\(label)-before")
        let backUp = app.buttons["Back up now"]
        XCTAssertTrue(backUp.waitForExistence(timeout: 30))
        backUp.tap()
        sleep(8)
        shot("\(label)-running")
        let until = Date().addingTimeInterval(600)
        while Date() < until {
            if backUp.exists, backUp.isEnabled,
               !app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Backing up' OR label CONTAINS 'Waiting'")).firstMatch.exists { break }
            sleep(5)
        }
        sleep(3)
        shot("\(label)-done")
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
