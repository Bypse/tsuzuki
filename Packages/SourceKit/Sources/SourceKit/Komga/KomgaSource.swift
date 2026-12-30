import Foundation

public enum ServerLogin: Hashable, Codable, Sendable {
    case none
    case apiKey(String)
    case password(user: String, password: String)

    var basicHeader: String? {
        guard case .password(let user, let password) = self else { return nil }
        return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }
}

public final class KomgaSource: MangaSource {
    public let id: SourceID
    public let kind = SourceKind.komga
    public let name: String
    public let syncsProgress = true

    private static let pageSize = 30
    private let base: URL
    private let http: HTTPClient

    public init(id: SourceID, name: String, base: URL, login: ServerLogin, transport: any HTTPTransport = URLSessionTransport()) {
        self.id = id
        self.name = name
        self.base = base
        var headers: [String: String] = [:]
        if case .apiKey(let key) = login { headers["X-API-Key"] = key }
        if let basic = login.basicHeader { headers["Authorization"] = basic }
        http = HTTPClient(transport: transport, headers: headers)
    }

    /// Confirms the address and sign-in work.
    public func check() async throws {
        struct User: Decodable { let id: String }
        _ = try await http.json(User.self, base.endpoint("api/v2/users/me"))
    }

    public func browse(_ listing: Listing, page: Int) async throws -> MangaPage {
        try await list(query: "", condition: nil, sort: listing == .latest ? "lastModified,desc" : "metadata.titleSort,asc", page: page)
    }

    private static let sorts: [(name: String, key: String)] = [
        ("Title", "metadata.titleSort"), ("Recently updated", "lastModified"), ("Recently added", "created"),
        ("Release date", "booksMetadata.releaseDate"), ("Number of books", "booksCount"),
    ]
    private static let readStates = [("Any", ""), ("Unread", "UNREAD"), ("In progress", "IN_PROGRESS"), ("Read", "READ")]

    public func filters() async throws -> [SourceFilter] {
        struct Library: Decodable { let id: String; let name: String }
        let libraries = try await http.json([Library].self, base.endpoint("api/v1/libraries"))
        return [
            .init(id: "sort", name: "Sort by", control: .sort(options: Self.sorts.map(\.name), index: 0, ascending: true)),
            .init(id: "read", name: "Read state", control: .select(options: Self.readStates.map(\.0), index: 0)),
            .init(id: "library", name: "Libraries", control: .group(libraries.map {
                .init(id: $0.id, name: $0.name, control: .toggle(false))
            })),
        ]
    }

    public func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        var conditions: [[String: Any]] = []
        var sort = query.isEmpty ? "metadata.titleSort,asc" : "relevance"
        for filter in filters {
            switch filter.control {
            case .sort(_, let index, let ascending) where Self.sorts.indices.contains(index):
                if query.isEmpty || index != 0 { sort = "\(Self.sorts[index].key),\(ascending ? "asc" : "desc")" }
            case .select(_, let index) where filter.id == "read" && index > 0 && Self.readStates.indices.contains(index):
                conditions.append(["readStatus": ["operator": "is", "value": Self.readStates[index].1]])
            case .group(let members):
                let chosen: [[String: Any]] = members.filter { $0.control == .toggle(true) }
                    .map { ["libraryId": ["operator": "is", "value": $0.id]] }
                if !chosen.isEmpty { conditions.append(["anyOf": chosen]) }
            default: break
            }
        }
        return try await list(query: query, condition: conditions.isEmpty ? nil : ["allOf": conditions], sort: sort, page: page)
    }

    private func list(query: String, condition: [String: Any]?, sort: String, page: Int) async throws -> MangaPage {
        var body: [String: Any] = [:]
        if !query.isEmpty { body["fullTextSearch"] = query }
        if let condition { body["condition"] = condition }
        let url = base.endpoint("api/v1/series/list", [("page", "\(page)"), ("size", "\(Self.pageSize)"), ("sort", sort)])
        let reply = try await http.json(KomgaPage<KomgaSeries>.self, url, method: "POST", body: jsonBody(body))
        return MangaPage(items: reply.content.map(summary), hasMore: !reply.last)
    }

    private func summary(_ series: KomgaSeries) -> MangaSummary {
        MangaSummary(id: series.id, title: series.metadata.title,
                     cover: ImageRef(url: base.endpoint("api/v1/series/\(series.id)/thumbnail")))
    }

    public func details(mangaID: String) async throws -> MangaDetails {
        let series = try await http.json(KomgaSeries.self, base.endpoint("api/v1/series/\(mangaID)"))
        let people = series.booksMetadata.authors
        func names(_ roles: Set<String>) -> [String] {
            var seen = Set<String>()
            return people.filter { roles.contains($0.role.lowercased()) && seen.insert($0.name).inserted }.map(\.name)
        }
        let status: PublicationStatus = switch series.metadata.status {
        case "ONGOING": .ongoing
        case "ENDED": .completed
        case "HIATUS": .hiatus
        case "ABANDONED": .cancelled
        default: .unknown
        }
        let direction: ReadingDirection? = switch series.metadata.readingDirection {
        case "RIGHT_TO_LEFT": .rightToLeft
        case "LEFT_TO_RIGHT": .leftToRight
        case "VERTICAL": .vertical
        case "WEBTOON": .webtoon
        default: nil
        }
        let synopsis = series.metadata.summary.isEmpty ? series.booksMetadata.summary : series.metadata.summary
        return MangaDetails(summary: summary(series), synopsis: synopsis, authors: names(["writer"]),
                            artists: names(["penciller", "artist"]), genres: series.metadata.genres, status: status,
                            suggestedDirection: direction, webURL: base.endpoint("series/\(mangaID)"))
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let url = base.endpoint("api/v1/series/\(mangaID)/books", [("unpaged", "true"), ("sort", "metadata.numberSort,desc")])
        return try await http.json(KomgaPage<KomgaBook>.self, url).content.filter { !$0.deleted }.map { book in
            ChapterInfo(id: book.id, mangaID: mangaID, title: book.metadata.title, number: book.metadata.numberSort,
                        date: Dates.parse(book.metadata.releaseDate ?? book.created), pageCount: book.media.pagesCount,
                        progress: book.readProgress.map { ReadProgress(page: max(0, $0.page - 1), isCompleted: $0.completed) })
        }
    }

    public func pages(chapterID: String) async throws -> [ImageRef] {
        struct Page: Decodable { let number: Int }
        let pages = try await http.json([Page].self, base.endpoint("api/v1/books/\(chapterID)/pages"))
        guard !pages.isEmpty else { throw SourceError.unsupportedFormat("Text-only EPUB") }
        return pages.enumerated().map { index, page in
            ImageRef(url: base.endpoint("api/v1/books/\(chapterID)/pages/\(page.number)"), chapterID: chapterID, index: index)
        }
    }

    public func imageData(_ image: ImageRef) async throws -> Data {
        guard image.url.sharesOrigin(with: base) else { throw SourceError.forbidden }
        return try await http.data(image.url, headers: ["Accept": "image/*"])
    }

    public func setProgress(_ progress: ReadProgress, chapterID: String, mangaID: String) async throws {
        // Komga counts pages from one and works out the page itself for finished books.
        let body: [String: Any] = progress.isCompleted ? ["completed": true] : ["page": progress.page + 1, "completed": false]
        _ = try await http.data(base.endpoint("api/v1/books/\(chapterID)/read-progress"), method: "PATCH", body: jsonBody(body))
    }

    public func setRead(_ isRead: Bool, chapterIDs: [String], mangaID: String) async throws {
        for chapter in chapterIDs {
            let url = base.endpoint("api/v1/books/\(chapter)/read-progress")
            if isRead {
                _ = try await http.data(url, method: "PATCH", body: jsonBody(["completed": true]))
            } else {
                _ = try await http.data(url, method: "DELETE")
            }
        }
    }
}

private struct KomgaPage<T: Decodable & Sendable>: Decodable, Sendable { let content: [T]; let last: Bool }
private struct KomgaAuthor: Decodable, Sendable { let name: String; let role: String }

private struct KomgaSeries: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        let title, summary, status: String
        let readingDirection: String?
        let genres: [String]
    }
    struct Books: Decodable, Sendable { let authors: [KomgaAuthor]; let summary: String }
    let id: String
    let metadata: Metadata
    let booksMetadata: Books
}

private struct KomgaBook: Decodable, Sendable {
    struct Media: Decodable, Sendable { let pagesCount: Int }
    struct Metadata: Decodable, Sendable { let title: String; let numberSort: Double; let releaseDate: String? }
    struct Progress: Decodable, Sendable { let page: Int; let completed: Bool }
    let id: String
    let created: String
    let deleted: Bool
    let media: Media
    let metadata: Metadata
    let readProgress: Progress?
}
