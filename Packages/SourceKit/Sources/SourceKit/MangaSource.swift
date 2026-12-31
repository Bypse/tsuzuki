import Foundation

/// One place manga can come from. Pages of results are numbered from zero.
public protocol MangaSource: Sendable {
    var id: SourceID { get }
    var kind: SourceKind { get }
    var name: String { get }
    var supportsLatest: Bool { get }
    /// Whether the server stores reading progress.
    var syncsProgress: Bool { get }
    /// Language code, or "all" when it covers several.
    var language: String { get }
    var icon: ImageRef? { get }
    /// Whether the source has its own options, read with `options()`.
    var hasOptions: Bool { get }
    var isAdult: Bool { get }

    func browse(_ listing: Listing, page: Int) async throws -> MangaPage
    func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage
    func filters() async throws -> [SourceFilter]
    func details(mangaID: String) async throws -> MangaDetails
    /// Chapters, newest first.
    func chapters(mangaID: String) async throws -> [ChapterInfo]
    func pages(chapterID: String) async throws -> [ImageRef]
    func imageData(_ image: ImageRef) async throws -> Data
    func setProgress(_ progress: ReadProgress, chapterID: String, mangaID: String) async throws
    func setRead(_ isRead: Bool, chapterIDs: [String], mangaID: String) async throws
}

public extension MangaSource {
    var syncsProgress: Bool { false }
    var supportsLatest: Bool { true }
    var language: String { "all" }
    var icon: ImageRef? { nil }
    var hasOptions: Bool { false }
    var isAdult: Bool { false }
    func filters() async throws -> [SourceFilter] { [] }
    func setProgress(_ progress: ReadProgress, chapterID: String, mangaID: String) async throws {}
    func setRead(_ isRead: Bool, chapterIDs: [String], mangaID: String) async throws {}
}

public enum SourceError: Error, Equatable, Sendable {
    case notSignedIn
    case forbidden
    case notFound
    case rateLimited(retryAfter: TimeInterval?)
    case server(status: Int)
    case badResponse
    case service(String)
    case unsupportedFormat(String)
    case externalChapter(URL)
}

extension SourceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "The server didn't accept your sign-in. Check it in Settings."
        case .forbidden: "The server refused this request."
        case .notFound: "This is no longer available from the source."
        case .rateLimited: "Too many requests. Wait a moment, then try again."
        case .server(let status): "The server had a problem (error \(status)). Try again later."
        case .badResponse: "The server sent a reply Tsuzuki couldn't read."
        case .service(let message): message
        case .unsupportedFormat(let format): "\(format) files can't be read in Tsuzuki."
        case .externalChapter: "This chapter is only available on the publisher's site."
        }
    }
}
