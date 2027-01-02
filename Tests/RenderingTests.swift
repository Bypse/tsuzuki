import SourceKit
import Testing
import UIKit
@testable import Tsuzuki

@Suite struct RenderingTests {
    private func image(_ size: CGSize, _ draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }

    @Test func cropsPlainBorders() throws {
        let page = image(CGSize(width: 1000, height: 1500)) {
            UIColor.white.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 1500))
            UIColor.black.setFill(); $0.fill(CGRect(x: 150, y: 200, width: 700, height: 1000))
        }
        let area = try #require(Renderer.contentArea(of: page.cgImage!))
        #expect(abs(area.minX - 150) < 15 && abs(area.minY - 200) < 15 && abs(area.width - 700) < 30 && abs(area.height - 1000) < 30)
    }

    @Test func leavesBlankAndFullPagesAlone() {
        for color in [UIColor.white, .black, .red] {
            let page = image(CGSize(width: 600, height: 900)) { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 600, height: 900)) }
            #expect(Renderer.contentArea(of: page.cgImage!) == nil)
        }
    }

    @Test func scalesByWidthForTallStrips() throws {
        let strip = image(CGSize(width: 1000, height: 6000)) { UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 6000)) }
        let result = try Renderer.render(strip.pngData()!, style: ImageStyle(maxWidth: 500))
        #expect(result.size == CGSize(width: 500, height: 3000))
        #expect(throws: Renderer.Problem.self) { try Renderer.render(Data("no".utf8), style: ImageStyle(maxWidth: 500)) }
    }

    @Test func coverColorsStayReadable() {
        for hue in stride(from: 0.0, to: 1, by: 0.05) {
            for saturation in [0.4, 0.65, 0.9] {
                let light = CoverPalette.readable(hue, saturation, onDark: false), dark = CoverPalette.readable(hue, saturation, onDark: true)
                #expect(CoverPalette.contrast(light, .white) >= 4.5)
                #expect(CoverPalette.contrast(dark, .black) >= 4.5)
            }
        }
    }

    @Test func findsTheStrongestColor() throws {
        let cover = image(CGSize(width: 300, height: 450)) {
            UIColor.white.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 450))
            UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        #expect(abs(try #require(CoverPalette.extract(from: cover)).hue - 2 / 3) < 0.05)
        let gray = image(CGSize(width: 300, height: 450)) { UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 450)) }
        #expect(CoverPalette.extract(from: gray) == nil)
    }

    @Test func oldPreferencesKeepNewDefaults() throws {
        let decoded = Preferences.decode(Data(#"{"theme": "black", "reader": {"cropBorders": true}, "gone": 1}"#.utf8))
        #expect(decoded.theme == .black && decoded.reader.cropBorders && decoded.reader.twoPagesInLandscape)
        #expect(decoded.keepsScreenOn)
        var changed = Preferences()
        changed.reader.direction = .webtoon
        changed.mangaDex.languages = ["fr"]
        #expect(Preferences.decode(try JSONEncoder().encode(changed)) == changed)
        #expect(Preferences.decode(Data("junk".utf8)) == Preferences())
    }

    @Test func updatingFromVersionOneChangesTheLookOnce() throws {
        let old = Preferences.decode(Data(#"{"theme": "light", "accent": "crimson", "reader": {"cropBorders": true}, "incognito": true}"#.utf8))
        #expect(old.theme == .black && old.accent == .sky && old.incognito)
        #expect(old.webtoonReader.cropBorders)
        var changed = old
        changed.theme = .light
        changed.webtoonReader.cropBorders = false
        #expect(Preferences.decode(try JSONEncoder().encode(changed)) == changed)
    }

    @Test func closingSwipes() {
        func begins(_ style: CloseGesture.Style, _ x: CGFloat, _ velocity: CGPoint) -> Bool {
            CloseGesture.begins(style: style, start: CGPoint(x: x, y: 300), velocity: velocity, width: 400).closes
        }
        let right = CGPoint(x: 500, y: 60), left = CGPoint(x: -500, y: 0), down = CGPoint(x: 40, y: 500), up = CGPoint(x: 0, y: -500)
        #expect(begins(.sideways, 200, right) && !begins(.sideways, 200, left) && !begins(.sideways, 200, down))
        #expect(begins(.edgeOrDown, 5, right) && !begins(.edgeOrDown, 200, right) && begins(.edgeOrDown, 200, down) && !begins(.edgeOrDown, 200, up))
        #expect(CloseGesture.begins(style: .edgeOrDown, start: CGPoint(x: 50, y: 0), velocity: right, width: 820).closes)
        #expect(CloseGesture.closes(distance: 200, velocity: 0, length: 400) && CloseGesture.closes(distance: 60, velocity: 900, length: 400))
        #expect(!CloseGesture.closes(distance: 60, velocity: 100, length: 400) && !CloseGesture.closes(distance: 300, velocity: -400, length: 400))
    }

    @Test func pageSlider() {
        func move(_ start: CGFloat, _ end: CGFloat, from page: Int, reversed: Bool = false) -> Int {
            PageSlider.page(from: start, to: end, current: page, count: 11, width: 238, isReversed: reversed)
        }
        // The thumb is 38 wide, so each of the ten steps is 20.
        #expect(PageSlider.position(of: 0, count: 11, width: 238, isReversed: false) == 19 && PageSlider.position(of: 0, count: 11, width: 238, isReversed: true) == 219)
        #expect(move(119, 119, from: 5) == 5 && move(130, 130, from: 5) == 5 && move(130, 150, from: 5) == 6)
        #expect(move(219, 219, from: 5) == 10 && move(119, -50, from: 5) == 0 && move(119, 900, from: 5) == 10)
        #expect(move(119, 139, from: 5, reversed: true) == 4 && move(119, 900, from: 5, reversed: true) == 0)
        #expect(PageSlider.page(from: 0, to: 50, current: 0, count: 1, width: 100, isReversed: false) == 0)
        #expect(PageSlider.page(from: 0, to: 50, current: 0, count: 0, width: 0, isReversed: true) == 0)
    }

    @Test func dayTitles() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), calendar = Calendar(identifier: .gregorian)
        func title(_ days: Int, relative: Bool = true) -> String {
            dayTitle(calendar.date(byAdding: .day, value: days, to: now)!, relative: relative, now: now, calendar: calendar)
        }
        #expect([0, -1, -3, 1, 4].map { title($0) } == ["Today", "Yesterday", "3 days ago", "Tomorrow", "In 4 days"])
        #expect(!title(-30).contains("ago") && title(0, relative: false) != "Today")
    }

    @Test func calendarStartsOnTheRightWeekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let march = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))! // a Sunday
        calendar.firstWeekday = 1
        #expect(UpcomingScreen.grid(for: march, calendar: calendar).count == 31)
        calendar.firstWeekday = 2
        let days = UpcomingScreen.grid(for: march, calendar: calendar)
        #expect(days.count == 37 && days[5] == nil && days[6] == march)
    }

    @Test func keychainRoundTrip() {
        // Unsigned test hosts may have no keychain access; then there is nothing to check.
        guard Keychain.set(ServerLogin.apiKey("a"), for: "test") else { return }
        Keychain.set(ServerLogin.apiKey("b"), for: "test")
        #expect(Keychain.get(ServerLogin.self, for: "test") == .apiKey("b"))
        Keychain.remove("test")
        #expect(Keychain.get(ServerLogin.self, for: "test") == nil)
    }
}
