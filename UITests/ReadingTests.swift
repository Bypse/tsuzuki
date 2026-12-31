import XCTest

/// Drives the app with its built-in demo library.
@MainActor
final class ReadingTests: XCTestCase {
    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"] + arguments
        app.launch()
        // The demo library saves its categories last, so nothing moves around after this.
        if !arguments.contains("-empty") {
            XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Slow burns'")).firstMatch.waitForExistence(timeout: 60))
            sleep(1)
        }
        return app
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tab(_ name: String, in app: XCUIApplication) {
        let bar = app.tabBars.buttons[name]
        (bar.exists ? bar : app.buttons[name].firstMatch).tap()
    }

    private func cover(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// A slow, exact drag across the whole screen, in fractions of its size.
    private func drag(_ app: XCUIApplication, from: CGVector, to: CGVector, hold: TimeInterval = 0) {
        app.coordinate(withNormalizedOffset: from).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to),
                                                         withVelocity: .default, thenHoldForDuration: hold)
    }

    private func button(_ start: String, in app: XCUIElement) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// Opens a row on a settings page. Limited to lists, because tabs can have the same names.
    private func openRow(_ name: String, in app: XCUIApplication) {
        let row = button(name, in: app.collectionViews.firstMatch)
        for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssert(row.waitForExistence(timeout: 5), name)
        row.tap()
    }

    override func setUp() { continueAfterFailure = false }

    func testReadLeaveAndResume() {
        let app = launch()
        let manga = cover("Paper Foxes", in: app)
        let paged = cover("Cartographer", in: app)
        XCTAssert(paged.waitForExistence(timeout: 20))
        XCTAssert(manga.exists)
        snap("library")
        paged.tap()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Chapter'")).firstMatch
        XCTAssert(resume.waitForExistence(timeout: 10))
        sleep(1)
        snap("manga")
        resume.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(slider.value as? String, "Page 4 of 8")
        sleep(1)
        snap("reader-controls")
        // Left edge is forward in a right-to-left manga.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        sleep(1)
        snap("reader")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        snap("reader-after-tap")
        XCTAssert(slider.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, "Page 5 of 8")
        app.buttons["Close"].tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Page 5 of 8'")).firstMatch.waitForExistence(timeout: 8))
    }

    func testReadsIntoTheNextChapter() {
        let app = launch()
        let manga = cover("Cartographer", in: app)
        XCTAssert(manga.waitForExistence(timeout: 20))
        manga.tap()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Chapter'")).firstMatch
        XCTAssert(resume.waitForExistence(timeout: 10))
        resume.tap()
        XCTAssert(app.sliders["Page"].waitForExistence(timeout: 10))
        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cartographer' AND label CONTAINS 'Chapter'")).firstMatch
        let before = title.label
        for _ in 0..<5 { app.swipeRight(velocity: .fast); usleep(700_000) }
        snap("reader-boundary")
        app.swipeRight(velocity: .fast)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(title.waitForExistence(timeout: 5))
        XCTAssertNotEqual(title.label, before)
    }

    func testWebtoon() {
        let app = launch("-long")
        let manga = cover("Paper Foxes", in: app)
        XCTAssert(manga.waitForExistence(timeout: 20))
        manga.tap()
        let start = app.buttons["Start Reading"]
        XCTAssert(start.waitForExistence(timeout: 10))
        start.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        measure(metrics: [XCTMemoryMetric(application: app)], options: { let o = XCTMeasureOptions(); o.iterationCount = 1; return o }()) {
            for _ in 0..<25 { app.swipeUp(velocity: .fast) }
        }
        snap("webtoon")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(slider.waitForExistence(timeout: 5))
        XCTAssertNotEqual(slider.value as? String, "Page 1 of 200")
        app.pinch(withScale: 2, velocity: 2)
        snap("webtoon-zoomed")
    }

    func testDownloadAndRead() {
        let app = launch("-theme-dark")
        let manga = cover("Seven Quiet", in: app)
        XCTAssert(manga.waitForExistence(timeout: 20))
        manga.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chapter 24'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10))
        if !row.isHittable { app.swipeUp() }
        sleep(1)
        row.press(forDuration: 2.5)
        app.buttons["Download"].firstMatch.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chapter 24' AND label CONTAINS 'Downloaded'")).firstMatch.waitForExistence(timeout: 20))
        snap("chapters")
        row.tap()
        XCTAssert(app.sliders["Page"].waitForExistence(timeout: 10))
    }

    func testSwipesCloseThings() {
        let app = launch()
        cover("Cartographer", in: app).tap()
        let resume = button("Continue Chapter", in: app)
        XCTAssert(resume.waitForExistence(timeout: 10))
        resume.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        // Letting go early keeps the reader open.
        drag(app, from: CGVector(dx: 0.01, dy: 0.5), to: CGVector(dx: 0.22, dy: 0.5), hold: 0.6)
        sleep(1); snap("swipe-cancelled")
        XCTAssert(slider.exists)
        drag(app, from: CGVector(dx: 0.01, dy: 0.5), to: CGVector(dx: 0.8, dy: 0.5))
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        XCTAssert(resume.waitForExistence(timeout: 5) && resume.isHittable)
        resume.tap()
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        drag(app, from: CGVector(dx: 0.5, dy: 0.3), to: CGVector(dx: 0.5, dy: 0.85))
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        sleep(1)
        // The manga page goes back from the middle too.
        drag(app, from: CGVector(dx: 0.4, dy: 0.3), to: CGVector(dx: 0.95, dy: 0.3))
        XCTAssert(resume.waitForNonExistence(timeout: 5))
        XCTAssert(cover("Paper Foxes", in: app).isHittable)
    }

    func testWebtoonSwipeAndHandsFree() {
        let app = launch()
        cover("Paper Foxes", in: app).tap()
        let start = app.buttons["Start Reading"]
        XCTAssert(start.waitForExistence(timeout: 10))
        start.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        let before = slider.value as? String
        app.buttons["Scroll by Itself"].tap()
        sleep(14)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(slider.waitForExistence(timeout: 5))
        XCTAssertNotEqual(slider.value as? String, before)
        snap("webtoon-controls")
        drag(app, from: CGVector(dx: 0.3, dy: 0.4), to: CGVector(dx: 0.9, dy: 0.4))
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        XCTAssert(button("Continue Chapter", in: app).waitForExistence(timeout: 8))
    }

    func testChapterSwipeActions() {
        let app = launch()
        cover("Seven Quiet", in: app).tap()
        let row = button("Chapter 24", in: app)
        XCTAssert(row.waitForExistence(timeout: 10))
        app.swipeUp()
        sleep(1)
        XCTAssertNotEqual(row.value as? String, "Read")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1); snap("chapter-swipe")
        app.buttons["Read"].firstMatch.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chapter 24' AND value == 'Read'")).firstMatch.waitForExistence(timeout: 5))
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

    func testLandscapeAndReaderSettings() {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launch("-theme-light")
        cover("Cartographer", in: app).tap()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Chapter'")).firstMatch
        XCTAssert(resume.waitForExistence(timeout: 10))
        sleep(1); snap("light-manga")
        resume.tap()
        XCTAssert(app.sliders["Page"].waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2); snap("landscape-controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1); snap("landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(app.buttons["Reader Settings"].waitForExistence(timeout: 5))
        app.buttons["Reader Settings"].tap()
        XCTAssert(app.switches["Only for this manga"].waitForExistence(timeout: 5) || app.swipeUpAndFindSwitch("Only for this manga"))
        snap("reader-settings")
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
        tab("Browse", in: app)
        button("Add a Server", in: app).tap()
        sleep(1); snap("add-server")
    }

    func testEmptyLibrary() {
        let app = launch("-empty")
        XCTAssert(app.buttons["Browse Manga"].waitForExistence(timeout: 20))
        snap("empty")
        app.buttons["Browse Manga"].tap()
        XCTAssert(app.navigationBars["Browse"].waitForExistence(timeout: 5))
    }

    func testAccessibility() throws {
        let app = launch()
        XCTAssert(cover("Paper Foxes", in: app).waitForExistence(timeout: 20))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait])
    }
}

private extension XCUIApplication {
    func swipeUpAndFindSwitch(_ title: String) -> Bool {
        swipeUp()
        return switches[title].firstMatch.waitForExistence(timeout: 5)
    }

    func swipeUpAndFind(_ title: String) -> Bool {
        swipeUp()
        return buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch.waitForExistence(timeout: 5)
    }
}
