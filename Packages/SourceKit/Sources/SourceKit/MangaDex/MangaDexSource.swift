import Foundation

public enum ContentRating: String, Codable, Sendable, CaseIterable {
    case safe, suggestive, erotica
}

public struct MangaDexOptions: Hashable, Codable, Sendable {
    public var languages: [String]
    public var ratings: Set<ContentRating>
    public var dataSaver: Bool

    public init(languages: [String] = ["en"], ratings: Set<ContentRating> = [.safe, .suggestive], dataSaver: Bool = false) {
        self.languages = languages
        self.ratings = ratings
        self.dataSaver = dataSaver
    }
}

public final class MangaDexSource: MangaSource {
    public let id = SourceID.mangaDex
    public let kind = SourceKind.mangaDex
    public let name = "MangaDex"

    private static let api = URL(string: "https://api.mangadex.org")!
    private static let covers = URL(string: "https://uploads.mangadex.org/covers")!
    private static let report = URL(string: "https://api.mangadex.network/report")!
    private static let pageSize = 30
    /// The API rejects anything past this many results.
    private static let maxResults = 10_000

    // Limits apply per address, so every instance shares them.
    private static let apiLimiter = RateLimiter(limit: 5, interval: .milliseconds(1100))
    private static let pageLimiter = RateLimiter(limit: 38, interval: .seconds(60))

    private let options: MangaDexOptions
    private let http: HTTPClient
    private let images: HTTPClient
    private let pageLimiter: RateLimiter

    public init(options: MangaDexOptions = .init(), transport: any HTTPTransport = URLSessionTransport()) {
        self.options = options
        http = HTTPClient(transport: transport, limiter: Self.apiLimiter)
        images = HTTPClient(transport: transport)
        pageLimiter = Self.pageLimiter
    }

    // MARK: Browsing

    public func browse(_ listing: Listing, page: Int) async throws -> MangaPage {
        switch listing {
        case .popular: try await list([("order[followedCount]", "desc")], page: page)
        case .latest: try await list([("order[latestUploadedChapter]", "desc")], page: page)
        }
    }

    public func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        var items: [(String, String)] = []
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { items.append(("title", query)) }
        items += Self.queryItems(for: filters, hasQuery: !query.isEmpty)
        return try await list(items, page: page)
    }

    private func list(_ extra: [(String, String)], page: Int) async throws -> MangaPage {
        let offset = page * Self.pageSize
        guard offset + Self.pageSize <= Self.maxResults else { return MangaPage(items: [], hasMore: false) }
        var query = extra + [("limit", "\(Self.pageSize)"), ("offset", "\(offset)"), ("includes[]", "cover_art"),
                             ("hasAvailableChapters", "true")]
        query += ratingItems + options.languages.map { ("availableTranslatedLanguage[]", $0) }
        let reply = try await http.json(DexList<DexManga>.self, Self.api.endpoint("manga", query))
        return MangaPage(items: reply.data.map(summary), hasMore: offset + reply.data.count < min(reply.total, Self.maxResults))
    }

    private var ratingItems: [(String, String)] {
        let ratings = options.ratings.isEmpty ? [ContentRating.safe] : options.ratings.sorted { $0.rawValue < $1.rawValue }
        return ratings.map { ("contentRating[]", $0.rawValue) }
    }

    // MARK: Filters

    private static let sorts: [(name: String, key: String)] = [
        ("Best match", "relevance"), ("Popularity", "followedCount"), ("Latest upload", "latestUploadedChapter"),
        ("Rating", "rating"), ("Title", "title"), ("Year", "year"), ("Recently added", "createdAt"),
    ]
    private static let statuses = ["ongoing", "completed", "hiatus", "cancelled"]
    private static let demographics = ["shounen", "shoujo", "seinen", "josei"]

    public func filters() async throws -> [SourceFilter] {
        let tags = try await http.json(DexList<DexTag>.self, Self.api.endpoint("manga/tag")).data
        var result: [SourceFilter] = [
            .init(id: "sort", name: "Sort by", control: .sort(options: Self.sorts.map(\.name), index: 0, ascending: false)),
            .init(id: "status", name: "Status", control: .group(Self.statuses.map {
                .init(id: $0, name: $0.capitalized, control: .toggle(false))
            })),
            .init(id: "demographic", name: "Audience", control: .group(Self.demographics.map {
                .init(id: $0, name: $0.capitalized, control: .toggle(false))
            })),
        ]
        for (group, title) in [("genre", "Genres"), ("theme", "Themes"), ("format", "Formats"), ("content", "Content warnings")] {
            let members = tags.filter { $0.attributes.group == group }
                .map { SourceFilter(id: $0.id, name: Self.localized($0.attributes.name) ?? "?", control: .triState(.ignore)) }
                .sorted { $0.name < $1.name }
            if !members.isEmpty { result.append(.init(id: "tag.\(group)", name: title, control: .group(members))) }
        }
        return result
    }

    static func queryItems(for filters: [SourceFilter], hasQuery: Bool) -> [(String, String)] {
        var items: [(String, String)] = []
        for filter in filters {
            switch filter.control {
            case .sort(_, let index, let ascending) where sorts.indices.contains(index):
                let key = sorts[index].key
                // Relevance means nothing without a search term.
                if key == "relevance" {
                    items.append(hasQuery ? ("order[relevance]", "desc") : ("order[followedCount]", "desc"))
                } else {
                    items.append(("order[\(key)]", ascending ? "asc" : "desc"))
                }
            case .group(let members):
                for member in members {
                    switch member.control {
                    case .toggle(true) where filter.id == "status": items.append(("status[]", member.id))
                    case .toggle(true) where filter.id == "demographic": items.append(("publicationDemographic[]", member.id))
                    case .triState(.include): items.append(("includedTags[]", member.id))
                    case .triState(.exclude): items.append(("excludedTags[]", member.id))
                    default: break
                    }
                }
            default: break
            }
        }
        return items
    }

    // MARK: Manga

    public func details(mangaID: String) async throws -> MangaDetails {
        let query = [("includes[]", "cover_art"), ("includes[]", "author"), ("includes[]", "artist")]
        let manga = try await http.json(DexEntity<DexManga>.self, Self.api.endpoint("manga/\(mangaID)", query)).data
        let tags = manga.attributes.tags ?? []
        let longStrip = tags.contains { $0.attributes.name["en"] == "Long Strip" }
        let language = manga.attributes.originalLanguage ?? "ja"
        return MangaDetails(
            summary: summary(manga),
            synopsis: Self.localized(manga.attributes.description) ?? "",
            authors: manga.names(of: "author"),
            artists: manga.names(of: "artist"),
            genres: tags.filter { $0.attributes.group != "content" }.compactMap { Self.localized($0.attributes.name) },
            status: PublicationStatus(rawValue: manga.attributes.status ?? "") ?? .unknown,
            suggestedDirection: longStrip ? .webtoon : (language == "ja" ? .rightToLeft : .leftToRight),
            webURL: URL(string: "https://mangadex.org/title/\(mangaID)"))
    }

    private func summary(_ manga: DexManga) -> MangaSummary {
        let file = manga.relationships.first { $0.type == "cover_art" }?.attributes?.fileName
        let cover = file.map { ImageRef(url: Self.covers.endpoint("\(manga.id)/\($0).512.jpg")) }
        return MangaSummary(id: manga.id, title: title(manga), cover: cover)
    }

    private func title(_ manga: DexManga) -> String {
        let attributes = manga.attributes
        for language in options.languages + ["en"] {
            if let title = attributes.title[language] ?? attributes.altTitles?.lazy.compactMap({ $0[language] }).first { return title }
        }
        return Self.localized(attributes.title) ?? "Untitled"
    }

    /// English when there is one, otherwise a stable choice.
    static func localized(_ text: [String: String]?) -> String? {
        guard let text else { return nil }
        return text["en"] ?? text.sorted { $0.key < $1.key }.first?.value
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        var result: [ChapterInfo] = []
        var offset = 0
        while offset < Self.maxResults {
            var query = [("limit", "500"), ("offset", "\(offset)"), ("includes[]", "scanlation_group"),
                         ("order[volume]", "desc"), ("order[chapter]", "desc")]
            query += options.languages.map { ("translatedLanguage[]", $0) }
            // The manga was already chosen, so don't silently hide some of its chapters.
            query += ["safe", "suggestive", "erotica", "pornographic"].map { ("contentRating[]", $0) }
            let reply = try await http.json(DexList<DexChapter>.self, Self.api.endpoint("manga/\(mangaID)/feed", query))
            result += reply.data.map { Self.chapter($0, mangaID: mangaID) }
            offset += 500
            if reply.data.isEmpty || offset >= reply.total { break }
        }
        return ChapterOrder.newestFirst(result)
    }

    private static func chapter(_ item: DexChapter, mangaID: String) -> ChapterInfo {
        let info = item.attributes
        let groups = item.relationships.filter { $0.type == "scanlation_group" }.compactMap { $0.attributes?.name }
        return ChapterInfo(
            id: item.id, mangaID: mangaID, title: info.title ?? "", number: info.chapter.flatMap(Double.init),
            volume: info.volume, language: info.translatedLanguage, group: groups.isEmpty ? nil : groups.joined(separator: ", "),
            date: Dates.parse(info.readableAt ?? info.publishAt), pageCount: info.pages,
            externalURL: info.externalUrl.flatMap(URL.init(string:)))
    }

    // MARK: Pages

    public func pages(chapterID: String) async throws -> [ImageRef] {
        try await pageLimiter.acquire()
        let server = try await http.json(DexAtHome.self, Self.api.endpoint("at-home/server/\(chapterID)"))
        let files = options.dataSaver ? server.chapter.dataSaver : server.chapter.data
        guard let base = URL(string: server.baseUrl), !files.isEmpty else { throw SourceError.notFound }
        let quality = options.dataSaver ? "data-saver" : "data"
        return files.enumerated().map { index, file in
            ImageRef(url: base.endpoint("\(quality)/\(server.chapter.hash)/\(file)"), chapterID: chapterID, index: index)
        }
    }

    public func imageData(_ image: ImageRef) async throws -> Data {
        do {
            return try await fetch(image)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            // Links expire after about 15 minutes and servers come and go, so ask for a fresh one once.
            guard let chapterID = image.chapterID, let index = image.index else { throw error }
            let fresh = try await pages(chapterID: chapterID)
            guard fresh.indices.contains(index) else { throw error }
            return try await fetch(fresh[index])
        }
    }

    private func fetch(_ image: ImageRef) async throws -> Data {
        let start = ContinuousClock.now
        do {
            let data = try await images.data(image.url)
            sendReport(image, bytes: data.count, success: true, since: start)
            return data
        } catch {
            if !Task.isCancelled { sendReport(image, bytes: 0, success: false, since: start) }
            throw error
        }
    }

    /// Volunteer-run image servers need a report for each load, good or bad.
    private func sendReport(_ image: ImageRef, bytes: Int, success: Bool, since start: ContinuousClock.Instant) {
        guard image.chapterID != nil, Self.needsReport(image.url) else { return }
        let elapsed = (ContinuousClock.now - start).components
        let milliseconds = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        let body: [String: Any] = ["url": image.url.absoluteString, "success": success, "cached": false,
                                   "bytes": bytes, "duration": milliseconds]
        guard let data = try? jsonBody(body) else { return }
        let client = images
        Task.detached(priority: .background) { _ = try? await client.data(Self.report, method: "POST", body: data) }
    }

    static func needsReport(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host != "mangadex.org" && !host.hasSuffix(".mangadex.org")
    }
}

// MARK: - API types

private struct DexList<T: Decodable & Sendable>: Decodable, Sendable { let data: [T]; let total: Int }
private struct DexEntity<T: Decodable & Sendable>: Decodable, Sendable { let data: T }

/// MangaDex sends `[]` instead of `{}` for an empty set of translations.
private struct DexText: Decodable, Sendable {
    let values: [String: String]
    init(from decoder: any Decoder) throws {
        values = (try? decoder.singleValueContainer().decode([String: String].self)) ?? [:]
    }
}

private struct DexRelationship: Decodable, Sendable {
    struct Attributes: Decodable, Sendable { let name: String?; let fileName: String? }
    let id: String
    let type: String
    let attributes: Attributes?
}

private struct DexTag: Decodable, Sendable {
    struct Attributes: Decodable, Sendable {
        let name: [String: String]
        let group: String
        enum CodingKeys: CodingKey { case name, group }
        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            name = try box.decode(DexText.self, forKey: .name).values
            group = try box.decode(String.self, forKey: .group)
        }
    }
    let id: String
    let attributes: Attributes
}

private struct DexManga: Decodable, Sendable {
    struct Attributes: Decodable, Sendable {
        let title: [String: String]
        let altTitles: [[String: String]]?
        let description: [String: String]?
        let originalLanguage: String?
        let status: String?
        let tags: [DexTag]?
        enum CodingKeys: CodingKey { case title, altTitles, description, originalLanguage, status, tags }
        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            title = try box.decode(DexText.self, forKey: .title).values
            altTitles = try box.decodeIfPresent([DexText].self, forKey: .altTitles)?.map(\.values)
            description = try box.decodeIfPresent(DexText.self, forKey: .description)?.values
            originalLanguage = try box.decodeIfPresent(String.self, forKey: .originalLanguage)
            status = try box.decodeIfPresent(String.self, forKey: .status)
            tags = try box.decodeIfPresent([DexTag].self, forKey: .tags)
        }
    }
    let id: String
    let attributes: Attributes
    let relationships: [DexRelationship]

    func names(of type: String) -> [String] { relationships.filter { $0.type == type }.compactMap { $0.attributes?.name } }
}

private struct DexChapter: Decodable, Sendable {
    struct Attributes: Decodable, Sendable {
        let title, volume, chapter, translatedLanguage, externalUrl, readableAt, publishAt: String?
        let pages: Int?
    }
    let id: String
    let attributes: Attributes
    let relationships: [DexRelationship]
}

private struct DexAtHome: Decodable, Sendable {
    struct Chapter: Decodable, Sendable { let hash: String; let data: [String]; let dataSaver: [String] }
    let baseUrl: String
    let chapter: Chapter
}
