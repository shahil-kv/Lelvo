import XCTest

/// Screenshots, light and dark, of the screens changed for EDGE_CASES.md (P1, P2, P5 and Save all to Photos'
/// entry points), in the bundled demo library. Runs in the normal suite: no account needed.
final class EdgeCaseScreensTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testChangedScreensLight() throws { try walk(.light) }
    func testChangedScreensDark() throws { try walk(.dark) }

    private func walk(_ appearance: XCUIDevice.Appearance) throws {
        XCUIDevice.shared.appearance = appearance
        let mode = appearance == .dark ? "dark" : "light"
        let app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-QABackgroundRefreshOff", "-autoBackup", "YES"]
        app.launch()
        app.openDemoLibrary()
        if app.buttons["Not now"].waitForExistence(timeout: 6) { app.buttons["Not now"].tap() }

        // Photos tab: the grid menu has Save all to Photos.
        let menu = app.buttons["Grid size"].firstMatch.exists ? app.buttons["Grid size"].firstMatch : app.navigationBars.buttons.matching(NSPredicate(format: "label CONTAINS 'More' OR identifier CONTAINS 'ellipsis'")).firstMatch
        if menu.waitForExistence(timeout: 10) {
            menu.tap()
            let item = app.buttons["Save All to Photos"]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Photos menu offers Save All to Photos")
            shot("photos-menu-\(mode)")
            item.tap()
            sleep(2)
            shot("save-all-sheet-\(mode)")
            app.buttons["Done"].firstMatch.tap()
        } else {
            shot("photos-no-menu-\(mode)")
        }

        // Backup tab: the Background App Refresh card.
        app.buttons["Backup"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Background App Refresh is off"].waitForExistence(timeout: 10), "P1 card shows")
        shot("backup-refresh-card-\(mode)")

        // Settings: Your data → Save all to Photos, and the album picker's shared-albums note.
        let gear = app.buttons["Settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 10))
        gear.tap()
        let saveAll = app.buttons["Save all to Photos"].firstMatch
        for _ in 0..<6 where !saveAll.isHittable { app.swipeUp() }
        XCTAssertTrue(saveAll.exists, "Settings has Save all to Photos")
        shot("settings-your-data-\(mode)")
        saveAll.tap()
        sleep(2)
        shot("settings-save-all-\(mode)")
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
