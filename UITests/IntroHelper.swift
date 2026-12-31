import XCTest

extension XCUIApplication {
    /// Walks through the five intro pages into the app, the way a user would, answering the system Photos prompt when
    /// access hasn't been decided (App Review 5.1.1(iv): "Continue" on page 5 always shows it). Ends on this device's
    /// photos with the "Turn on backup" card; nothing has signed in.
    func openAppWithoutStorage(file: StaticString = #filePath, line: UInt = #line) {
        let start = buttons["Get started"]
        XCTAssertTrue(start.waitForExistence(timeout: 20), "The intro should open on a fresh install", file: file, line: line)
        start.tap()
        let next = buttons["Continue"], finish = buttons["Start using Lelvo"]
        for _ in 0..<6 where !finish.exists {
            guard next.waitForExistence(timeout: 5) else { break }
            next.tap()
            // The Photos prompt is a springboard sheet on recent iOS, not always an alert: find its button.
            let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
                .matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
            if deny.waitForExistence(timeout: 2) { deny.tap() }
        }
        // Answering the Photos prompt on page 5 can carry the app straight onto the photos.
        let card = buttons["turnOnBackup"]
        if !card.waitForExistence(timeout: 2) {
            XCTAssertTrue(finish.waitForExistence(timeout: 5), "Page 5 ends with Start using Lelvo", file: file, line: line)
            finish.tap()
        }
        XCTAssertTrue(card.waitForExistence(timeout: 10),
                      "The app opens on the photos with the Turn on backup card, no sign-in", file: file, line: line)
    }

    /// The intro, then Turn on backup and Telegram: ends on the Telegram sign-in, as before storage became a choice.
    func passIntro(file: StaticString = #filePath, line: UInt = #line) {
        openAppWithoutStorage(file: file, line: line)
        chooseTelegram(file: file, line: line)
    }

    /// From the photos with no storage: Turn on backup, then Telegram, to its sign-in.
    func chooseTelegram(file: StaticString = #filePath, line: UInt = #line) {
        buttons["turnOnBackup"].tap()
        let telegram = buttons["storage-telegram"]
        XCTAssertTrue(telegram.waitForExistence(timeout: 5), "The chooser lists Telegram", file: file, line: line)
        telegram.tap()
        let next = buttons["storage-continue"]
        if next.waitForExistence(timeout: 3) { next.tap() }
    }

    /// The App Review sign-in (reserved number and code) into the bundled sample library.
    func openDemoLibrary(file: StaticString = #filePath, line: UInt = #line) {
        passIntro(file: file, line: line)
        let phone = textFields["Phone number"]
        XCTAssertTrue(phone.waitForExistence(timeout: 15), file: file, line: line)
        let dial = textFields["Country code"]
        dial.waitUntilHittable()
        dial.tap()
        dial.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "1")
        phone.tap()
        phone.typeText("5550100199")
        buttons["Continue"].tap()
        let code = textFields["Login code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10), file: file, line: line)
        code.tap(); code.typeText("24680")
        let allow = buttons["Allow Access"]
        let begin = buttons["Start using Lelvo"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10) || begin.exists, file: file, line: line)
        if allow.exists {
            allow.tap()
            let dontAllow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Don’t Allow"]
            if dontAllow.waitForExistence(timeout: 30) { dontAllow.tap() }
        }
        XCTAssertTrue(begin.waitForExistence(timeout: 15), file: file, line: line)
        begin.tap()
    }
}

extension XCUIElement {
    /// Waits out the sign-in screen's slide-in after the storage chooser closes: a tap during it lands before the field
    /// can take focus, and typing then fails ("Neither element nor any descendant has keyboard focus").
    func waitUntilHittable(timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !(exists && isHittable), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        // One more beat for the presentation to finish settling.
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }
}
