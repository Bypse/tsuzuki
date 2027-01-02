import XCTest

/// Drives the app with its built-in demo library.
@MainActor
class AppTestCase: XCTestCase {
    func launch(_ arguments: String...) -> XCUIApplication {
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

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func tab(_ name: String, in app: XCUIApplication) {
        let bar = app.tabBars.buttons[name]
        (bar.exists ? bar : app.buttons[name].firstMatch).tap()
    }

    func cover(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// A slow, exact drag across the whole screen, in fractions of its size.
    func drag(_ app: XCUIApplication, from: CGVector, to: CGVector, hold: TimeInterval = 0) {
        app.coordinate(withNormalizedOffset: from).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to),
                                                         withVelocity: .default, thenHoldForDuration: hold)
    }

    func button(_ start: String, in app: XCUIElement) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// Opens a row on a settings page. Limited to lists, because tabs can have the same names.
    func openRow(_ name: String, in app: XCUIApplication) {
        let row = button(name, in: app.collectionViews.firstMatch)
        for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssert(row.waitForExistence(timeout: 5), name)
        row.tap()
    }

    override func setUp() { continueAfterFailure = false }
}

extension XCUIApplication {
    func swipeUpAndFindSwitch(_ title: String) -> Bool {
        swipeUp()
        return switches[title].firstMatch.waitForExistence(timeout: 5)
    }

    func swipeUpAndFind(_ title: String) -> Bool {
        swipeUp()
        return buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch.waitForExistence(timeout: 5)
    }
}

extension XCUIApplication {
    func swipeUpAndFindText(_ text: String) -> Bool {
        swipeUp()
        return staticTexts[text].waitForExistence(timeout: 5)
    }
}
