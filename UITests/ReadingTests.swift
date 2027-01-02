import XCTest

/// Opening, reading and leaving manga.
@MainActor
final class ReadingTests: AppTestCase {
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
        drag(app, from: CGVector(dx: 0.05, dy: 0.5), to: CGVector(dx: 0.22, dy: 0.5), hold: 0.6)
        sleep(1); snap("swipe-cancelled")
        XCTAssert(slider.exists)
        drag(app, from: CGVector(dx: 0.05, dy: 0.5), to: CGVector(dx: 0.8, dy: 0.5))
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        XCTAssert(resume.waitForExistence(timeout: 5) && resume.isHittable)
        resume.tap()
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        drag(app, from: CGVector(dx: 0.5, dy: 0.3), to: CGVector(dx: 0.5, dy: 0.85))
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        sleep(1)
        // The manga page goes back from well inside the edge too. iOS cancels a slow drag that ends near the middle.
        snap("before-back-swipe")
        drag(app, from: CGVector(dx: 0.25, dy: 0.3), to: CGVector(dx: 0.97, dy: 0.3))
        sleep(1); snap("after-back-swipe")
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
        sleep(20)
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
        let row = button("Chapter 20", in: app)
        XCTAssert(button("Chapter 24", in: app).waitForExistence(timeout: 10))
        for _ in 0..<3 where !(row.exists && row.frame.maxY < app.frame.height * 0.7) { app.swipeUp(velocity: .slow); sleep(1) }
        XCTAssertNotEqual(row.value as? String, "Read")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1); snap("chapter-swipe")
        app.buttons["Read"].firstMatch.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chapter 20' AND value == 'Read'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// Counts pages across chapters, so a jump to another chapter shows up too. Demo chapters have 8 pages.
    private func place(_ app: XCUIApplication) -> Int {
        let slider = app.sliders["Page"]
        if !slider.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssert(slider.waitForExistence(timeout: 5))
        sleep(1)
        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS ', Chapter ' OR label CONTAINS 'Foxes Chapter '")).firstMatch.label
        func number(_ text: String, after: String) -> Int { text.components(separatedBy: after).last.flatMap { Int($0.prefix { $0.isNumber }) } ?? -100 }
        return number(title, after: "Chapter ") * 8 + number(slider.value as? String ?? "", after: "Page ")
    }

    func testDoubleTapKeepsThePlaceInWebtoons() {
        let app = launch()
        cover("Paper Foxes", in: app).tap()
        let start = app.buttons["Start Reading"]
        XCTAssert(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssert(app.sliders["Page"].waitForExistence(timeout: 10))
        // Several chapters in, where a wrong position is far away.
        for _ in 0..<16 where place(app) < 33 { for _ in 0..<5 { app.swipeUp(velocity: .fast) }; sleep(2) }
        XCTAssertGreaterThan(place(app), 32)
        for (x, y) in [(0.5, 0.5), (0.3, 0.25), (0.7, 0.7), (0.9, 0.5), (0.1, 0.4)] {
            let before = place(app), spot = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
            for step in ["in", "out"] {
                spot.doubleTap()
                sleep(1)
                // A small scroll makes the reader work out its page again.
                drag(app, from: CGVector(dx: 0.5, dy: 0.5), to: CGVector(dx: 0.5, dy: 0.46), hold: 0.3)
                sleep(1)
                XCTAssertLessThanOrEqual(abs(place(app) - before), 1, "Zooming \(step) at \(x), \(y)")
            }
        }
        // Zooming while the strip is still moving.
        let before = place(app)
        app.swipeUp(velocity: .fast)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(1)
        let after = place(app)
        XCTAssert((before - 1...before + 8).contains(after), "From \(before) to \(after)")
        snap("webtoon-double-tap")
        app.pinch(withScale: 0.4, velocity: -2)
        sleep(1)
        drag(app, from: CGVector(dx: 0.5, dy: 0.5), to: CGVector(dx: 0.5, dy: 0.46), hold: 0.3)
        XCTAssertLessThanOrEqual(abs(place(app) - after), 1, "Pinching out")
    }

    func testDoubleTapKeepsThePage() {
        let app = launch()
        cover("Cartographer", in: app).tap()
        let resume = button("Continue Chapter", in: app)
        XCTAssert(resume.waitForExistence(timeout: 10))
        resume.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        for x in [0.5, 0.9, 0.1] {
            let spot = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.45))
            spot.doubleTap()
            sleep(1); snap("double-tap-\(x)")
            // Dragging a zoomed page only moves around it, even at its edge.
            for end in [0.85, 0.15] { drag(app, from: CGVector(dx: 0.5, dy: 0.4), to: CGVector(dx: end, dy: 0.4)); sleep(1) }
            XCTAssert(slider.exists, "Zooming at \(x) turned the page")
            XCTAssertEqual(slider.value as? String, "Page 4 of 8")
            spot.doubleTap()
            sleep(1)
            XCTAssertEqual(slider.value as? String, "Page 4 of 8")
        }
        // Turning pages works again afterwards.
        app.swipeRight(velocity: .fast)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(slider.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, "Page 5 of 8")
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
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        sleep(2); snap("after-reader-settings")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

}
