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

    @Test func keychainRoundTrip() {
        // Unsigned test hosts may have no keychain access; then there is nothing to check.
        guard Keychain.set(ServerLogin.apiKey("a"), for: "test") else { return }
        Keychain.set(ServerLogin.apiKey("b"), for: "test")
        #expect(Keychain.get(ServerLogin.self, for: "test") == .apiKey("b"))
        Keychain.remove("test")
        #expect(Keychain.get(ServerLogin.self, for: "test") == nil)
    }
}
