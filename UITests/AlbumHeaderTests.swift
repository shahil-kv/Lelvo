import XCTest

/// An album opened from Collections shows its cover, dates and counts above the photos, with Play and Map (the
/// design review's album page). Favorites in the sample library has enough items for the large cover.
final class AlbumHeaderTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestDemoLibrary", "-UITestDemoCount", "600", "-UITestDemoAlbums"]
        app.launch()
        XCTAssertTrue(app.collectionViews["galleryGrid"].cells.firstMatch.waitForExistence(timeout: 30))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAlbumShowsCoverAndPlays() {
        app.buttons["Collections"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 20))
        // The pinned Favorites tile at the top of Collections opens the album page.
        let favorites = app.buttons["Favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
        favorites.tap()
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), "The album offers Play")
        XCTAssertTrue(app.collectionViews["galleryGrid"].cells.firstMatch.exists, "Its photos are under the header")
        Thread.sleep(forTimeInterval: 1.5)
        shot("album-top")
        app.collectionViews["galleryGrid"].swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot("album-scrolled")
        XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout: 5), "The bar names the album once the cover has gone")
        app.collectionViews["galleryGrid"].swipeDown()
        app.collectionViews["galleryGrid"].swipeDown()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10), "Play opens the story")
        Thread.sleep(forTimeInterval: 1.5)
        shot("album-playing")
        app.buttons["Close"].tap()
        XCTAssertTrue(play.waitForExistence(timeout: 10), "Closing returns to the album")
    }
}

/// The Collections tab's new parts on the sample library: pinned shortcuts, large memory cards and the map preview.
final class CollectionsLayoutTests: XCTestCase {
    func testPinnedRowAndMap() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestDemoLibrary", "-UITestDemoCount", "600", "-UITestDemoAlbums"]
        app.launch()
        XCTAssertTrue(app.collectionViews["galleryGrid"].cells.firstMatch.waitForExistence(timeout: 30))
        app.buttons["Collections"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "collections-top"; shot.lifetime = .keepAlways; add(shot)
        for title in ["Favorites", "Videos", "Map", "Recently Deleted"] {
            XCTAssertTrue(app.buttons[title].firstMatch.exists, "\(title) is pinned")
        }
        app.swipeUp()
        Thread.sleep(forTimeInterval: 2)
        let lower = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); lower.name = "collections-lower"; lower.lifetime = .keepAlways; add(lower)
        app.buttons["Recently Deleted"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Recently Deleted"].waitForExistence(timeout: 10), "A pinned tile opens its screen")
    }
}
