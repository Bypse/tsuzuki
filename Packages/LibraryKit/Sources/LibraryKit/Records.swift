import Foundation
import GRDB
import SourceKit

/// Identifies a manga or chapter across all sources.
public struct ItemKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let source: SourceID
    public let remoteID: String

    public init(source: SourceID, remoteID: String) {
        self.source = source
        self.remoteID = remoteID
    }

    public var description: String { "\(source.rawValue)|\(remoteID)" }
}

public struct Manga: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "manga"

    public var id: String
    public var sourceID: String
    public var remoteID: String
    public var title: String
    public var cover: ImageRef?
    /// The source's cover, while `cover` is one chosen from a page.
    public var originalCover: ImageRef?
    public var synopsis = ""
    public var authors: [String] = []
    public var artists: [String] = []
    public var genres: [String] = []
    public var status = PublicationStatus.unknown
    public var suggestedDirection: ReadingDirection?
    public var webURL: URL?
    public var inLibrary = false
    public var addedAt: Date?
    /// When details and chapters were last fetched.
    public var refreshedAt: Date?
    public var lastReadAt: Date?
    /// Reader choices made for this manga only, encoded by the app.
    public var readerSettings: Data?
    public var trackerID: Int?

    public init(source: SourceID, summary: MangaSummary) {
        id = ItemKey(source: source, remoteID: summary.id).description
        sourceID = source.rawValue
        remoteID = summary.id
        title = summary.title
        cover = summary.cover
    }

    public var source: SourceID { SourceID(rawValue: sourceID) }

    /// Pictures chosen here have addresses like `cover://custom/name.jpg`, which the app finds in its own folder.
    public static let customCoverScheme = "cover"
    public var hasCustomCover: Bool { cover?.url.scheme == Self.customCoverScheme }

    mutating func apply(_ details: MangaDetails) {
        title = details.summary.title
        if hasCustomCover { originalCover = details.summary.cover ?? originalCover } else { cover = details.summary.cover ?? cover }
        synopsis = details.synopsis
        authors = details.authors
        artists = details.artists
        genres = details.genres
        status = details.status
        suggestedDirection = details.suggestedDirection
        webURL = details.webURL
    }
}

public struct Chapter: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chapter"

    public var id: String
    public var mangaID: String
    public var remoteID: String
    public var title: String
    public var number: Double?
    public var volume: String?
    public var language: String?
    public var scanGroup: String?
    public var date: Date?
    public var pageCount: Int?
    public var externalURL: URL?
    /// Position in the source's list, where 0 is the newest.
    public var position: Int
    public var isRead = false
    public var lastPage = 0
    public var readAt: Date?
    public var isBookmarked = false
    /// When this chapter was first seen after the manga joined the library.
    public var foundAt: Date?
    /// Progress has changed here but hasn't reached the server yet.
    public var needsSync = false

    init(_ info: ChapterInfo, manga: Manga, position: Int) {
        id = ItemKey(source: manga.source, remoteID: info.id).description
        mangaID = manga.id
        remoteID = info.id
        title = info.title
        number = info.number
        volume = info.volume
        language = info.language
        scanGroup = info.group
        date = info.date
        pageCount = info.pageCount
        externalURL = info.externalURL
        self.position = position
    }

    /// The source's view of this chapter, for ordering and navigation.
    public var info: ChapterInfo {
        ChapterInfo(id: id, mangaID: mangaID, title: title, number: number, volume: volume, language: language, group: scanGroup,
                    date: date, pageCount: pageCount, externalURL: externalURL)
    }

    public var isStarted: Bool { !isRead && lastPage > 0 }
    /// Comes from a file on this device, so there's nothing to download.
    public var isOwnFile: Bool { id.hasPrefix(SourceID.files.rawValue + "|") }
}

public struct LibraryCategory: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "category"
    public var id: String
    public var name: String
    public var position: Int
    /// Set for categories that fill themselves.
    public var rule: SmartRule?

    public init(id: String = UUID().uuidString, name: String, position: Int, rule: SmartRule? = nil) {
        self.id = id
        self.name = name
        self.position = position
        self.rule = rule
    }
}

struct MangaCategory: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "mangaCategory"
    var mangaID: String
    var categoryID: String
}

public enum DownloadState: String, Codable, Sendable { case queued, running, paused, failed, done }

public struct Download: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "download"
    public var id: String { chapterID }
    public var chapterID: String
    public var state: DownloadState
    public var position: Int
    public var finishedPages = 0
    public var totalPages = 0
    public var bytes = 0
    public var error: String?

    enum CodingKeys: String, CodingKey { case chapterID, state, position, finishedPages, totalPages, bytes, error }
}

public struct ReadingSession: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "readingSession"
    public var id: String
    public var mangaID: String
    public var chapterID: String
    public var startedAt: Date
    public var seconds: Double
    public var pages: Int
}

/// A server the person added. Its password or key is kept in the Keychain, not here.
public struct Server: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "server"
    public var id: String
    public var kind: SourceKind
    public var name: String
    public var url: URL
    public var position: Int
    /// Suwayomi sources, remembered so the app can open while the server is off.
    public var sources: [SuwayomiSourceInfo]

    public init(id: String = UUID().uuidString, kind: SourceKind, name: String, url: URL, position: Int = 0,
                sources: [SuwayomiSourceInfo] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.url = url
        self.position = position
        self.sources = sources
    }
}

// MARK: - Combined results

public struct ShelfItem: Hashable, Sendable, Identifiable, Decodable, FetchableRecord {
    public var id: String { manga.id }
    public var manga: Manga
    public var unread: Int
    public var downloaded: Int
    public var total: Int
    public var newestChapter: Date?
}

public struct ChapterItem: Hashable, Sendable, Identifiable, Decodable, FetchableRecord {
    public var id: String { chapter.id }
    public var chapter: Chapter
    public var download: Download?
    public var isDownloaded: Bool { download?.state == .done }
}

public struct FeedItem: Hashable, Sendable, Identifiable, Decodable, FetchableRecord {
    public var id: String { chapter.id }
    public var chapter: Chapter
    public var manga: Manga
    public var download: Download?
}

public struct ReadingStats: Hashable, Sendable {
    public var seconds: Double = 0
    public var pages = 0
    public var chapters = 0
    public var titles = 0
    public var currentStreak = 0
    public var longestStreak = 0
    /// Seconds read on each day, by start of day.
    public var days: [Date: Double] = [:]

    public init() {}
}
