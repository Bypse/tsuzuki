import Foundation

public final class KavitaSource: MangaSource {
    public let id: SourceID
    public let kind = SourceKind.kavita
    public let name: String
    public let syncsProgress = true

    private static let pageSize = 30
    private let base: URL
    private let apiKey: String
    private let http: HTTPClient

    public init(id: SourceID, name: String, base: URL, apiKey: String, transport: any HTTPTransport = URLSessionTransport()) {
        self.id = id
        self.name = name
        self.base = base
        self.apiKey = apiKey
        http = HTTPClient(transport: transport, headers: ["x-api-key": apiKey])
    }

    public func check() async throws {
        _ = try await http.json([KavitaLibrary].self, base.endpoint("api/Library/libraries"))
    }

    public func browse(_ listing: Listing, page: Int) async throws -> MangaPage {
        // Sort fields: 1 is the title, 4 is when a chapter was last added.
        try await list(sort: listing == .latest ? 4 : 1, ascending: listing != .latest, page: page)
    }

    private static let sorts: [(name: String, field: Int)] = [
        ("Title", 1), ("Recently added", 2), ("Recently changed", 3), ("Latest chapter", 4),
    ]

    public func filters() async throws -> [SourceFilter] {
        [.init(id: "sort", name: "Sort by", control: .sort(options: Self.sorts.map(\.name), index: 0, ascending: true))]
    }

    public func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        guard query.isEmpty else {
            // Search returns everything at once.
            guard page == 0 else { return MangaPage(items: [], hasMore: false) }
            let url = base.endpoint("api/Search/search", [("queryString", query), ("includeChapterAndFiles", "false")])
            let reply = try await http.json(KavitaSearch.self, url)
            return MangaPage(items: reply.series.map { summary(id: $0.seriesId, name: $0.name) }, hasMore: false)
        }
        if case .sort(_, let index, let ascending)? = filters.first(where: { $0.id == "sort" })?.control, Self.sorts.indices.contains(index) {
            return try await list(sort: Self.sorts[index].field, ascending: ascending, page: page)
        }
        return try await browse(.popular, page: page)
    }

    private func list(sort: Int, ascending: Bool, page: Int) async throws -> MangaPage {
        let body: [String: Any] = [
            "id": 0, "name": "", "statements": [Any](), "combination": 1, "limitTo": 0, "entityType": 0,
            "sortOptions": ["sortField": sort, "isAscending": ascending] as [String: Any],
        ]
        let url = base.endpoint("api/Series/all-v2", [("PageNumber", "\(page + 1)"), ("PageSize", "\(Self.pageSize)")])
        let series = try await http.json([KavitaSeries].self, url, method: "POST", body: jsonBody(body))
        return MangaPage(items: series.map { summary(id: $0.id, name: $0.name) }, hasMore: series.count == Self.pageSize)
    }

    private func summary(id: Int, name: String) -> MangaSummary {
        MangaSummary(id: "\(id)", title: name, cover: ImageRef(url: base.endpoint("api/Image/series-cover", [("seriesId", "\(id)")])))
    }

    public func details(mangaID: String) async throws -> MangaDetails {
        async let seriesReply = http.json(KavitaSeries.self, base.endpoint("api/Series/\(mangaID)"))
        async let metadataReply = http.json(KavitaMetadata.self, base.endpoint("api/Series/metadata", [("seriesId", mangaID)]))
        let (series, metadata) = try await (seriesReply, metadataReply)
        let status: PublicationStatus = switch metadata.publicationStatus {
        case 0: .ongoing
        case 1: .hiatus
        case 2, 4: .completed
        case 3: .cancelled
        default: .unknown
        }
        return MangaDetails(
            summary: summary(id: series.id, name: series.name), synopsis: metadata.summary ?? "",
            authors: metadata.writers.map(\.name), artists: metadata.pencillers.map(\.name),
            genres: metadata.genres.map(\.title), status: status,
            webURL: base.endpoint("library/\(series.libraryId)/series/\(series.id)"))
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let detail = try await http.json(KavitaDetail.self, base.endpoint("api/Series/series-detail", [("seriesId", mangaID)]))
        var seen = Set<Int>()
        var result: [ChapterInfo] = []
        func add(_ chapter: KavitaChapter, volume: KavitaVolume?) {
            guard seen.insert(chapter.id).inserted else { return }
            // Kavita marks "no number" with ±100000.
            let number = chapter.minNumber.flatMap { abs($0) >= 100_000 ? nil : $0 }
            let volumeNumber = volume?.minNumber.flatMap { abs($0) >= 100_000 ? nil : $0 }
            var title = chapter.titleName ?? ""
            if title.isEmpty, number == nil {
                title = volumeNumber.map { "Volume \($0.formatted(.number.grouping(.never)))" } ?? chapter.title ?? chapter.range ?? ""
            }
            let date = Dates.parse(chapter.releaseDate) ?? Dates.parse(chapter.createdUtc)
            let progress = chapter.pagesRead > 0
                ? ReadProgress(page: min(chapter.pagesRead, max(chapter.pages - 1, 0)), isCompleted: chapter.pagesRead >= chapter.pages) : nil
            result.append(ChapterInfo(
                id: "\(chapter.id)", mangaID: mangaID, title: title, number: chapter.isSpecial ? nil : number ?? volumeNumber,
                volume: volumeNumber.map { $0.formatted(.number.grouping(.never)) }, date: date, pageCount: chapter.pages, progress: progress))
        }
        for volume in detail.volumes { for chapter in volume.chapters ?? [] { add(chapter, volume: volume) } }
        for chapter in detail.chapters + detail.storylineChapters + detail.specials { add(chapter, volume: nil) }
        return ChapterOrder.newestFirst(result)
    }

    public func pages(chapterID: String) async throws -> [ImageRef] {
        let info = try await info(chapterID)
        if info.seriesFormat == 3 { throw SourceError.unsupportedFormat("EPUB") }
        let pdf = info.seriesFormat == 4 ? [("extractPdf", "true")] : []
        return (0..<info.pages).map { page in
            ImageRef(url: base.endpoint("api/Reader/image", [("chapterId", chapterID), ("page", "\(page)")] + pdf), chapterID: chapterID, index: page)
        }
    }

    private func info(_ chapterID: String) async throws -> KavitaChapterInfo {
        try await http.json(KavitaChapterInfo.self, base.endpoint("api/Reader/chapter-info", [("chapterId", chapterID)]))
    }

    public func imageData(_ image: ImageRef) async throws -> Data {
        guard image.url.sharesOrigin(with: base) else { throw SourceError.forbidden }
        // Page images need the key in the address as well. It's added here so it's never stored with the page list.
        let url = image.chapterID == nil ? image.url : image.url.appending(queryItems: [URLQueryItem(name: "apiKey", value: apiKey)])
        return try await http.data(url)
    }

    public func setProgress(_ progress: ReadProgress, chapterID: String, mangaID: String) async throws {
        let info = try await info(chapterID)
        guard let chapter = Int(chapterID), let series = Int(mangaID) else { throw SourceError.notFound }
        let page = progress.isCompleted ? info.pages : progress.page
        let body: [String: Any] = ["volumeId": info.volumeId, "chapterId": chapter, "pageNum": page,
                                   "seriesId": series, "libraryId": info.libraryId]
        _ = try await http.data(base.endpoint("api/Reader/progress"), method: "POST", body: jsonBody(body))
    }

    public func setRead(_ isRead: Bool, chapterIDs: [String], mangaID: String) async throws {
        guard let series = Int(mangaID) else { throw SourceError.notFound }
        let body: [String: Any] = ["seriesId": series, "volumeIds": [Int](), "chapterIds": chapterIDs.compactMap(Int.init),
                                   "generateReadingSession": false]
        let path = isRead ? "api/Reader/mark-multiple-read" : "api/Reader/mark-multiple-unread"
        _ = try await http.data(base.endpoint(path), method: "POST", body: jsonBody(body))
    }
}

private struct KavitaLibrary: Decodable, Sendable { let id: Int; let name: String? }
private struct KavitaSeries: Decodable, Sendable { let id: Int; let name: String; let libraryId: Int }
private struct KavitaSearch: Decodable, Sendable {
    struct Hit: Decodable, Sendable { let seriesId: Int; let name: String }
    let series: [Hit]
}
private struct KavitaMetadata: Decodable, Sendable {
    struct Person: Decodable, Sendable { let name: String }
    struct Genre: Decodable, Sendable { let title: String }
    let summary: String?
    let genres: [Genre]
    let writers, pencillers: [Person]
    let publicationStatus: Int
}
private struct KavitaChapter: Decodable, Sendable {
    let id: Int
    let range, title, titleName, releaseDate, createdUtc: String?
    let minNumber: Double?
    let pages, pagesRead: Int
    let isSpecial: Bool
}
private struct KavitaVolume: Decodable, Sendable { let id: Int; let minNumber: Double?; let chapters: [KavitaChapter]? }
private struct KavitaDetail: Decodable, Sendable {
    let specials, chapters, storylineChapters: [KavitaChapter]
    let volumes: [KavitaVolume]
}
private struct KavitaChapterInfo: Decodable, Sendable { let volumeId, libraryId, pages, seriesFormat: Int }
