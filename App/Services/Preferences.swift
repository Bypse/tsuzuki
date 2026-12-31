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
    case sky, crimson, tangerine, matcha, ocean, iris, graphite

    var name: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .sky: Color(light: 0x3A5BA8, dark: 0xAEC6FF)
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

enum AppTab: String, Codable, CaseIterable, Sendable {
    case library, updates, browse, history, more
    var name: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .library: "books.vertical.fill"
        case .updates: "bolt.fill"
        case .browse: "safari.fill"
        case .history: "clock.fill"
        case .more: "gearshape.fill"
        }
    }
}

enum TitleSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large
    var name: String { rawValue.capitalized }
    var font: Font {
        switch self {
        case .small: .caption.weight(.medium)
        case .medium: .subheadline.weight(.medium)
        case .large: .body.weight(.medium)
        }
    }
}

enum PagePosition: String, Codable, CaseIterable, Sendable {
    case left, center, right
    var name: String { "Bottom \(rawValue)" }
    var alignment: Alignment {
        switch self {
        case .left: .bottomLeading
        case .center: .bottom
        case .right: .bottomTrailing
        }
    }
}

/// What swiping a chapter to the left offers.
enum ChapterAction: String, Codable, CaseIterable, Sendable {
    case read, bookmark, download, none

    var name: String {
        switch self {
        case .read: "Mark as read"
        case .bookmark: "Bookmark"
        case .download: "Download"
        case .none: "Nothing"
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
    /// Which look these settings were made for. Raised when the default look changes.
    var look = Preferences.currentLook
    static let currentLook = 1

    var startTab = AppTab.library
    var confirmsRemoval = true
    var haptics = true

    var theme = Theme.black
    var accent = Accent.sky
    var coverColors = true
    /// Zero fits as many as suit the screen.
    var coverColumns = 0
    var coverCorners = 10.0
    var titleSize = TitleSize.medium
    var relativeDates = true

    var libraryLayout = LibraryLayout.grid
    var librarySort = LibrarySort.lastRead
    var libraryAscending = false
    var showUnreadBadges = true
    var showDownloadBadges = false
    var showCategoryCounts = false
    var showContinueButton = false
    /// Where newly saved manga go.
    var defaultCategory: String?

    var oldestChaptersFirst = false
    var onlyUnreadChapters = false
    var onlyDownloadedChapters = false
    var hidesDuplicateChapters = false
    var firstChapterAction = ChapterAction.read
    var secondChapterAction = ChapterAction.download

    var pinnedSources: [String] = []
    var lastSource: String?
    var hiddenLanguages: Set<String> = []
    var showsAdultExtensions = false

    var mangaDex = MangaDexOptions()

    var reader = ReaderSettings()
    /// For series made to be read as one long strip.
    var webtoonReader = ReaderSettings()
    var swipeToClose = true
    /// Points per second.
    var autoScrollSpeed = 90.0
    var skipsReadChapters = false
    var preloadedPages = 4
    var pageNumberPosition = PagePosition.center
    /// Upcoming chapters to keep downloaded while reading.
    var downloadsAhead = 0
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
    var checksOnOpen = true
    var hoursBetweenChecks = 12
    var checksOnWiFiOnly = false
    var skipsFinished = false
    var skipsUnstarted = false
    var excludedCategories: Set<String> = []
    var notifiesAboutUpdates = false

    var backups = BackupSchedule.weekly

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
              var result = try? JSONDecoder().decode(Preferences.self, from: merged) else { return defaults }
        if saved["look"] == nil { (result.theme, result.accent) = (defaults.theme, defaults.accent) }
        // Version 1.0 had one set of reader settings for everything.
        if saved["webtoonReader"] == nil { result.webtoonReader = result.reader }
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
