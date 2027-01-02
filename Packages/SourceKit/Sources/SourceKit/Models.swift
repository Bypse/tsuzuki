import Foundation

/// Identifies which kind of service a manga comes from.
public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case mangaDex, suwayomi, komga, kavita
    /// Comics kept on this device.
    case files
}

/// Stable identifier of a source, such as `mangadex` or `komga:<server id>`.
public struct SourceID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let mangaDex = SourceID(rawValue: "mangadex")
    public static let files = SourceID(rawValue: "files")
}

public enum PublicationStatus: String, Codable, Sendable {
    case ongoing, completed, hiatus, cancelled, unknown
}

public enum ReadingDirection: String, Codable, Sendable {
    case rightToLeft, leftToRight, vertical, webtoon
}

public struct MangaSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var cover: ImageRef?

    public init(id: String, title: String, cover: ImageRef? = nil) {
        self.id = id
        self.title = title
        self.cover = cover
    }
}

public struct MangaDetails: Hashable, Codable, Sendable {
    public var summary: MangaSummary
    public var synopsis: String
    public var authors: [String]
    public var artists: [String]
    public var genres: [String]
    public var status: PublicationStatus
    public var suggestedDirection: ReadingDirection?
    public var webURL: URL?

    public init(summary: MangaSummary, synopsis: String = "", authors: [String] = [], artists: [String] = [],
                genres: [String] = [], status: PublicationStatus = .unknown,
                suggestedDirection: ReadingDirection? = nil, webURL: URL? = nil) {
        self.summary = summary
        self.synopsis = synopsis
        self.authors = authors
        self.artists = artists
        self.genres = genres
        self.status = status
        self.suggestedDirection = suggestedDirection
        self.webURL = webURL
    }
}

/// Reading position. `page` is zero-based.
public struct ReadProgress: Hashable, Codable, Sendable {
    public var page: Int
    public var isCompleted: Bool
    public init(page: Int, isCompleted: Bool) {
        self.page = page
        self.isCompleted = isCompleted
    }
}

public struct ChapterInfo: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var mangaID: String
    public var title: String
    public var number: Double?
    public var volume: String?
    public var language: String?
    public var group: String?
    public var date: Date?
    public var pageCount: Int?
    /// Set when the chapter can only be read on the publisher's own site.
    public var externalURL: URL?
    /// Progress stored on the server, for sources that keep it.
    public var progress: ReadProgress?

    public init(id: String, mangaID: String, title: String, number: Double? = nil, volume: String? = nil,
                language: String? = nil, group: String? = nil, date: Date? = nil, pageCount: Int? = nil,
                externalURL: URL? = nil, progress: ReadProgress? = nil) {
        self.id = id
        self.mangaID = mangaID
        self.title = title
        self.number = number
        self.volume = volume
        self.language = language
        self.group = group
        self.date = date
        self.pageCount = pageCount
        self.externalURL = externalURL
        self.progress = progress
    }
}

/// Points at an image. Load it through the source that created it, which adds any sign-in it needs.
public struct ImageRef: Hashable, Codable, Sendable {
    public var url: URL
    /// Chapter and page the image belongs to, used to renew expired links.
    public var chapterID: String?
    public var index: Int?

    public init(url: URL, chapterID: String? = nil, index: Int? = nil) {
        self.url = url
        self.chapterID = chapterID
        self.index = index
    }

    /// Cache key that survives link renewal.
    public var cacheKey: String {
        if let chapterID, let index { return "page/\(url.host() ?? "")/\(chapterID)/\(index)/\(url.lastPathComponent)" }
        return url.absoluteString
    }
}

public struct MangaPage: Sendable, Equatable {
    public var items: [MangaSummary]
    public var hasMore: Bool
    public init(items: [MangaSummary], hasMore: Bool) {
        self.items = items
        self.hasMore = hasMore
    }
}

public enum Listing: Hashable, Sendable {
    case popular, latest
}
