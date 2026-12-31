import XCTest

/// Visits every screen, and tries the features outside the reader.
@MainActor
final class ScreenTests: AppTestCase {
    func testScreens() {
        let app = launch("-continue")
        sleep(1); snap("main-library")
        tab("Updates", in: app); sleep(1); snap("main-updates")
        XCTAssert(app.navigationBars["Updates"].exists)
        let more = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'new chapters'")).firstMatch
        XCTAssert(more.exists)
        more.tap(); sleep(1); snap("main-updates-open")
        app.buttons["Upcoming"].firstMatch.tap()
        XCTAssert(app.navigationBars["Upcoming"].waitForExistence(timeout: 5))
        sleep(1); snap("main-upcoming")
        app.navigationBars["Upcoming"].buttons.firstMatch.tap()
        tab("History", in: app); sleep(1); snap("main-history")
        app.buttons["Search"].firstMatch.tap()
        XCTAssert(app.textFields["Search history"].waitForExistence(timeout: 5))
        app.textFields["Search history"].typeText("cartographer")
        sleep(1); snap("main-history-search")
        XCTAssertFalse(app.staticTexts["The Lighthouse Below"].exists)
        app.buttons["Cancel"].firstMatch.tap()
        tab("Browse", in: app); sleep(1); snap("main-browse")
        button("Demo Shelf", in: app).tap()
        XCTAssert(cover("Glass Orchard", in: app).waitForExistence(timeout: 10) || app.swipeUpAndFind("Glass Orchard"))
        snap("main-source")
        app.buttons["Filters"].firstMatch.tap()
        XCTAssert(app.navigationBars["Filters"].waitForExistence(timeout: 5))
        sleep(1); snap("main-filters")
        app.buttons["Close"].firstMatch.tap()
        tab("More", in: app); sleep(1); snap("main-more")
        app.swipeUp(); sleep(1); snap("main-more-end")
    }

    func testSettingsScreens() {
        let app = launch()
        tab("More", in: app)
        let inside = ["Library": ["Updates"], "Servers": ["MangaDex"], "Downloads": ["Download Settings", "Storage"]]
        for name in ["General", "Appearance", "Library", "Reader", "Servers", "Tracking", "Extensions", "Backup & Restore", "Security", "Reading Insights",
                     "Downloads", "Help", "About"] {
            openRow(name, in: app)
            XCTAssert(app.navigationBars[name].waitForExistence(timeout: 5), name)
            sleep(1); snap("settings-" + name.replacingOccurrences(of: " ", with: "-"))
            for page in inside[name] ?? [] {
                openRow(page, in: app)
                XCTAssert(app.navigationBars[page].waitForExistence(timeout: 5), page)
                sleep(1); snap("settings-" + page.replacingOccurrences(of: " ", with: "-"))
                app.navigationBars[page].buttons.firstMatch.tap()
                XCTAssert(app.navigationBars[name].waitForExistence(timeout: 5), name)
            }
            app.navigationBars[name].buttons.firstMatch.tap()
            XCTAssert(app.navigationBars["More"].waitForExistence(timeout: 5))
        }
        // Scrolling down shrinks the tab bar to one button.
        app.swipeDown()
        tab("Browse", in: app)
        button("Add a Server", in: app).tap()
        sleep(1); snap("add-server")
    }

    func testMigrateAndUndo() {
        let app = launch()
        tab("Browse", in: app)
        app.segmentedControls.buttons["Migrate"].tap()
        XCTAssert(button("Demo Shelf", in: app).waitForExistence(timeout: 5))
        snap("migrate-sources")
        button("Demo Shelf", in: app).tap()
        XCTAssert(button("Cartographer", in: app).waitForExistence(timeout: 5))
        sleep(1); snap("migrate-list")
        button("Cartographer", in: app).tap()
        XCTAssert(app.navigationBars["Move Manga"].waitForExistence(timeout: 5))
        XCTAssert(button("Cartographer", in: app).waitForExistence(timeout: 10))
        sleep(2); snap("migrate-choose")
        button("Cartographer", in: app).tap()
        XCTAssert(app.alerts.buttons["Move"].waitForExistence(timeout: 10))
        snap("migrate-confirm")
        app.alerts.buttons["Move"].tap()
        XCTAssert(app.buttons["Undo"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Remove from library"].exists)
        app.buttons["Undo"].tap()
        XCTAssert(app.buttons["Add to library"].waitForExistence(timeout: 5))
    }

    func testExtensionsAndSourceSettings() {
        let app = launch("-server")
        tab("Browse", in: app)
        XCTAssert(app.buttons["Night Reader (EN) Settings"].waitForExistence(timeout: 10))
        app.buttons["Pin Night Reader (EN)"].tap()
        XCTAssert(app.buttons["Unpin Night Reader (EN)"].waitForExistence(timeout: 5))
        sleep(1); snap("browse-server")
        app.buttons["Night Reader (EN) Settings"].tap()
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Data saver'")).firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        sleep(1); snap("source-settings")
        XCTAssertEqual(toggle.value as? String, "0")
        app.navigationBars.buttons.firstMatch.tap()
        app.segmentedControls.buttons["Extensions (1)"].tap()
        XCTAssert(app.buttons["Update Night Reader"].waitForExistence(timeout: 5))
        snap("extensions")
        app.buttons["Update All"].tap()
        XCTAssert(app.buttons["Update Night Reader"].waitForNonExistence(timeout: 5))
        app.buttons["Install Lantern Scans"].tap()
        XCTAssert(app.buttons["Remove Lantern Scans"].waitForExistence(timeout: 5))
    }

    func testUndoInHistory() {
        let app = launch()
        tab("History", in: app)
        let remove = app.buttons.matching(identifier: "Remove from History")
        XCTAssert(remove.firstMatch.waitForExistence(timeout: 5))
        let count = remove.count
        remove.firstMatch.tap()
        XCTAssert(app.buttons["Undo"].waitForExistence(timeout: 5))
        snap("history-undo")
        XCTAssertEqual(remove.count, count - 1)
        app.buttons["Undo"].tap()
        sleep(2)
        XCTAssertEqual(remove.count, count)
    }

    func testLargeText() {
        let app = launch("-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL", "-continue")
        snap("large-library")
        for name in ["Updates", "Browse", "History", "More"] { tab(name, in: app); sleep(1); snap("large-" + name.lowercased()) }
    }

    func testAccessibility() throws {
        let app = launch()
        XCTAssert(cover("Paper Foxes", in: app).waitForExistence(timeout: 20))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait])
    }

    func testEmptyLibrary() {
        let app = launch("-empty")
        XCTAssert(app.buttons["Browse Manga"].waitForExistence(timeout: 20))
        snap("empty")
        app.buttons["Browse Manga"].tap()
        XCTAssert(app.navigationBars["Browse"].waitForExistence(timeout: 5))
    }
}
