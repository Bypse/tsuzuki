import Foundation
import LibraryKit
import SourceKit
import SwiftUI

enum Theme: String, Codable, CaseIterable, Sendable {
    case system, light, dark, black

    var name: String {
        switch self {
        case .system: "Match device"
        case .light: "Light"
        case .dark: "Dark"
        case .black: "True black"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .black: .dark
        }
    }
}

enum Accent: String, Codable, CaseIterable, Sendable {
    case crimson, tangerine, matcha, ocean, iris, graphite

    var name: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .crimson: Color(light: 0xC92A45, dark: 0xFF6B7F)
        case .tangerine: Color(light: 0xB54A08, dark: 0xFF9B52)
        case .matcha: Color(light: 0x2F7A3E, dark: 0x7FD08B)
        case .ocean: Color(light: 0x0B6BB8, dark: 0x64B5FF)
        case .iris: Color(light: 0x6A45C9, dark: 0xAE95FF)
        case .graphite: Color(light: 0x4A4F57, dark: 0xC3C8D0)
        }
    }
}

enum LibraryLayout: String, Codable, CaseIterable, Sendable {
    case grid, compact, list

    var name: String {
        switch self {
        case .grid: "Covers"
        case .compact: "Compact covers"
        case .list: "List"
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .compact: "square.grid.3x3"
        case .list: "list.bullet"
        }
    }
}

extension TapZones {
    var name: String {
        switch self {
        case .edges: "Left and right edges"
        case .lShape: "L-shape"
        case .off: "Off"
        }
    }
}

enum PageTone: String, Codable, CaseIterable, Sendable {
    case original, grayscale, sepia, inverted
    var name: String { rawValue.capitalized }
}

enum ReaderBackground: String, Codable, CaseIterable, Sendable {
    case black, gray, white
    var name: String { rawValue.capitalized }

    var color: UIColor {
        switch self {
        case .black: .black
        case .gray: UIColor(white: 0.16, alpha: 1)
        case .white: .white
        }
    }
}

struct ReaderSettings: Codable, Hashable, Sendable {
    /// Nil follows the manga's own reading direction.
    var direction: ReadingDirection?
    var twoPagesInLandscape = true
    /// Shifts pairs by one so that spreads line up.
    var offsetSpreads = false
    var cropBorders = false
    var tone = PageTone.original
    var webtoonMargin = 0.0
}

struct Preferences: Codable, Hashable, Sendable {
    var theme = Theme.system
    var accent = Accent.crimson
    var coverColors = true

    var libraryLayout = LibraryLayout.grid
    var librarySort = LibrarySort.lastRead
    var libraryAscending = false
    var showUnreadBadges = true
    var showDownloadBadges = false

    var mangaDex = MangaDexOptions()

    var reader = ReaderSettings()
    var tapZones = TapZones.edges
    var swapTapZones = false
    var animatesTurns = true
    var showsPageNumber = true
    var keepsScreenOn = true
    var readerBackground = ReaderBackground.black
    var dimming = 0.0
    var warmth = 0.0

    var downloadsOnWiFiOnly = true
    var deletesAfterReading = false
    var downloadsNewChapters = false

    var refreshesInBackground = true
    var notifiesAboutUpdates = false

    var incognito = false
    var appLock = false
    var aniListClientID = ""

    private static let key = "preferences"

    /// Settings missing from an older version keep their defaults.
    static func decode(_ data: Data?) -> Preferences {
        let defaults = Preferences()
        guard let data, let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONEncoder().encode(defaults),
              let known = try? JSONSerialization.jsonObject(with: base) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: merge(known, saved)),
              let result = try? JSONDecoder().decode(Preferences.self, from: merged) else { return defaults }
        return result
    }

    private static func merge(_ base: [String: Any], _ saved: [String: Any]) -> [String: Any] {
        base.merging(saved) { old, new in
            if let old = old as? [String: Any], let new = new as? [String: Any] { return merge(old, new) }
            return new
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Preferences { decode(defaults.data(forKey: key)) }
    func save(to defaults: UserDefaults = .standard) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}
