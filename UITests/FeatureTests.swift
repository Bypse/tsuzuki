import XCTest

/// Page bookmarks, covers, jumping back, smart categories and comics from files.
@MainActor
final class FeatureTests: AppTestCase {
    private func read(_ title: String, in app: XCUIApplication) -> XCUIElement {
        cover(title, in: app).tap()
        let resume = button("Continue Chapter", in: app)
        XCTAssert(resume.waitForExistence(timeout: 10))
        resume.tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        sleep(1)
        return slider
    }

    func testBookmarkPageAndCover() {
        let app = launch()
        let slider = read("Cartographer", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(forDuration: 0.9)
        XCTAssert(app.navigationBars["Page 4"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Share"].waitForExistence(timeout: 10))
        sleep(1); snap("page-sheet")
        app.buttons["Use as Cover"].tap()
        XCTAssert(app.navigationBars["Page 4"].waitForNonExistence(timeout: 10))
        app.buttons["Bookmark or Share"].tap()
        sleep(1); snap("bookmark-menu")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["Bookmark This Page"].tap()
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(slider.waitForNonExistence(timeout: 5))
        sleep(1); snap("page-ribbon")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1) // The bars slide in, and a tap before that lands on the page.
        app.buttons["Close"].tap()
        XCTAssert(app.buttons["More"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); snap("chosen-cover")
        app.navigationBars.buttons["More"].tap()
        XCTAssert(app.buttons["Use Original Cover"].waitForExistence(timeout: 5))
        sleep(1); snap("manga-menu")
        app.buttons["Bookmarked Pages"].tap()
        let mark = button("Cartographer's Daughter, Chapter", in: app.scrollViews.firstMatch)
        XCTAssert(mark.waitForExistence(timeout: 5))
        sleep(1); snap("bookmarks")
        mark.tap()
        XCTAssert(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(slider.value as? String, "Page 4 of 8")
        app.buttons["Close"].tap()
        app.buttons["Edit"].tap()
        button("Remove Cartographer's Daughter", in: app).tap()
        XCTAssert(app.staticTexts["No bookmarked pages"].waitForExistence(timeout: 5))
        app.buttons["Undo"].tap()
        XCTAssert(mark.waitForExistence(timeout: 5))
    }

    func testJumpBack() {
        let app = launch()
        let slider = read("Cartographer", in: app)
        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cartographer' AND label CONTAINS 'Chapter'")).firstMatch
        let chapter = title.label
        let back = button("Back to Page 4", in: app)
        for round in 1...3 {
            // Pages run from right to left here, so the first one is at the right end.
            slider.coordinate(withNormalizedOffset: CGVector(dx: 4.0 / 7, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssert(back.waitForExistence(timeout: 5), "Round \(round): \(slider.value as? String ?? "")")
            XCTAssertEqual(slider.value as? String, "Page 1 of 8")
            if round == 1 { sleep(1); snap("jump-back") }
            back.tap()
            XCTAssert(back.waitForNonExistence(timeout: 5))
            sleep(1); snap("jumped-back-\(round)")
            XCTAssertEqual(slider.value as? String, "Page 4 of 8", "Round \(round)")
        }
        // Touching the track goes there too, and stopping halfway lands on that page.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5)).tap()
        XCTAssert(back.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, "Page 8 of 8")
        back.tap()
        sleep(2); snap("jumped-back-from-end")
        XCTAssertEqual(slider.value as? String, "Page 4 of 8")
        app.buttons["Next Chapter"].firstMatch.tap()
        let chapterBack = button("Back to Chapter", in: app)
        XCTAssert(chapterBack.waitForExistence(timeout: 8))
        sleep(1); snap("jump-back-chapter")
        XCTAssertNotEqual(title.label, chapter)
        chapterBack.tap()
        sleep(2)
        XCTAssertEqual(title.label, chapter)
        XCTAssertEqual(slider.value as? String, "Page 4 of 8")
    }

    func testSmartCategory() {
        let app = launch()
        app.navigationBars.buttons["More"].tap()
        app.buttons["Edit Categories"].tap()
        app.buttons["New Smart Category"].tap()
        XCTAssert(app.navigationBars["Smart Category"].waitForExistence(timeout: 5))
        let started = app.switches["Not started"].firstMatch
        XCTAssert(started.waitForExistence(timeout: 5))
        sleep(2) // The sheet is still moving up.
        (started.switches.firstMatch.exists ? started.switches.firstMatch : started).tap()
        XCTAssert(app.staticTexts["4 manga match now."].waitForExistence(timeout: 5) || app.swipeUpAndFindText("4 manga match now."))
        snap("smart-editor")
        app.buttons["Done"].firstMatch.tap()
        XCTAssert(app.navigationBars["Smart Category"].waitForNonExistence(timeout: 5))
        sleep(1); snap("categories-smart")
        app.buttons["Save"].firstMatch.tap()
        let chip = button("Not started", in: app)
        XCTAssert(chip.waitForExistence(timeout: 5))
        sleep(1)
        chip.tap()
        sleep(1); snap("smart-shelf")
        XCTAssert(cover("Paper Foxes", in: app).exists)
        XCTAssertFalse(cover("Cartographer", in: app).exists)
    }

    func testOwnFiles() {
        let app = launch("-files")
        XCTAssert(app.navigationBars["Add to Library"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.textFields["Series name"].value as? String, "River Lanterns")
        sleep(1); snap("add-files")
        app.buttons["Add"].firstMatch.tap()
        XCTAssert(app.navigationBars["Add to Library"].waitForNonExistence(timeout: 20))
        XCTAssert(cover("River Lanterns", in: app).waitForExistence(timeout: 10))
        tab("Browse", in: app)
        XCTAssert(app.buttons["Add Files"].waitForExistence(timeout: 5))
        sleep(1); snap("browse-files")
        button("My Files", in: app).tap()
        XCTAssert(cover("River Lanterns", in: app).waitForExistence(timeout: 10))
        cover("River Lanterns", in: app).tap()
        XCTAssert(app.staticTexts["3 Chapters"].waitForExistence(timeout: 10))
        XCTAssert(app.staticTexts["Ines Vale"].exists)
        sleep(1); snap("files-manga")
        app.buttons["Start Reading"].tap()
        let slider = app.sliders["Page"]
        XCTAssert(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(slider.value as? String, "Page 1 of 12")
        sleep(1); snap("files-reader")
        app.buttons["Close"].tap()
        let pdf = button("Chapter 3", in: app)
        for _ in 0..<3 where !(pdf.exists && pdf.isHittable) { app.swipeUp(velocity: .slow) }
        pdf.tap()
        XCTAssert(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(slider.value as? String, "Page 1 of 4")
        sleep(1); snap("files-pdf")
        app.buttons["Close"].tap()
        app.navigationBars.buttons["More"].tap()
        app.buttons["Delete Files"].tap()
        sleep(1); snap("files-delete")
        app.buttons.matching(identifier: "Delete Files").allElementsBoundByIndex.last?.tap()
        XCTAssert(app.staticTexts["No files yet"].waitForExistence(timeout: 10))
        snap("files-empty")
    }
}
