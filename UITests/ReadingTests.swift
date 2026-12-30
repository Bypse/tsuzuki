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
            XCTAssert(app.buttons["Slow burns"].waitForExistence(timeout: 60))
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
        let app = launch()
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

    func testScreens() {
        let app = launch("-theme-dark")
        XCTAssert(cover("Paper Foxes", in: app).waitForExistence(timeout: 20))
        sleep(1)
        snap("dark-library")
        tab("Updates", in: app); sleep(1); snap("dark-updates")
        XCTAssert(app.navigationBars["Updates"].exists)
        tab("History", in: app); sleep(1); snap("dark-history")
        app.buttons["Statistics"].firstMatch.tap(); sleep(1); snap("dark-stats")
        tab("Browse", in: app); sleep(1); snap("dark-browse")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Demo Shelf'")).firstMatch.tap()
        XCTAssert(cover("Glass Orchard", in: app).waitForExistence(timeout: 10) || app.swipeUpAndFind("Glass Orchard"))
        snap("dark-source")
        app.buttons["Filters"].firstMatch.tap()
        XCTAssert(app.navigationBars["Filters"].waitForExistence(timeout: 5))
        sleep(1); snap("dark-filters")
        app.buttons["Close"].firstMatch.tap()
        tab("More", in: app); sleep(1); snap("dark-more")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Appearance'")).firstMatch.tap(); sleep(1); snap("dark-appearance")
    }

    func testLandscapeAndReaderSettings() {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launch("-theme-dark")
        cover("Cartographer", in: app).tap()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue Chapter'")).firstMatch
        XCTAssert(resume.waitForExistence(timeout: 10))
        sleep(1); snap("dark-manga")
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
        for name in ["Downloads", "Reader", "Library and Updates", "Privacy", "MangaDex", "Servers", "AniList"] {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssert(row.waitForExistence(timeout: 5), name)
            if !row.isHittable { app.swipeUp() }
            row.tap()
            XCTAssert(app.navigationBars[name].waitForExistence(timeout: 5), name)
            sleep(1); snap("settings-" + name.replacingOccurrences(of: " ", with: "-"))
            app.navigationBars[name].buttons.firstMatch.tap()
        }
        tab("Browse", in: app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add a Server'")).firstMatch.tap()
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
