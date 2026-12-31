import Foundation

/// One installed extension source on a Suwayomi server.
public final class SuwayomiSource: MangaSource {
    public let id: SourceID
    public let kind = SourceKind.suwayomi
    public let info: SuwayomiSourceInfo
    public let syncsProgress = true
    public var name: String { info.displayName }
    public var supportsLatest: Bool { info.supportsLatest }

    public var language: String { info.lang }
    public var icon: ImageRef? { server.icon(info.iconUrl) }
    public var hasOptions: Bool { info.isConfigurable == true }
    public var isAdult: Bool { info.contentWarning == "NSFW" }

    let server: SuwayomiServer

    public init(id: SourceID, info: SuwayomiSourceInfo, server: SuwayomiServer) {
        self.id = id
        self.info = info
        self.server = server
    }

    public func browse(_ listing: Listing, page: Int) async throws -> MangaPage {
        try await fetch(listing == .latest ? "LATEST" : "POPULAR", page: page)
    }

    public func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        try await fetch("SEARCH", query: query, filters: Self.changes(filters), page: page)
    }

    private func fetch(_ type: String, query: String? = nil, filters: [[String: Any]] = [], page: Int) async throws -> MangaPage {
        struct Reply: Decodable {
            struct Box: Decodable { let hasNextPage: Bool; let mangas: [SuwaManga] }
            let fetchSourceManga: Box
        }
        var input: [String: Any] = ["source": info.id, "type": type, "page": page + 1]
        if let query { input["query"] = query }
        if !filters.isEmpty { input["filters"] = filters }
        let reply = try await server.run("""
            mutation($input: FetchSourceMangaInput!) {
              fetchSourceManga(input: $input) { hasNextPage mangas { id title thumbnailUrl } }
            }
            """, ["input": input], as: Reply.self).fetchSourceManga
        return MangaPage(items: reply.mangas.map(summary), hasMore: reply.hasNextPage)
    }

    private func summary(_ manga: SuwaManga) -> MangaSummary {
        MangaSummary(id: "\(manga.id)", title: manga.title, cover: manga.thumbnailUrl.flatMap(server.resolve).map { ImageRef(url: $0) })
    }

    // MARK: Filters

    public func filters() async throws -> [SourceFilter] {
        struct Reply: Decodable { struct Box: Decodable { let filters: [SuwaFilter] }; let source: Box }
        let leaf = """
            type: __typename
            ... on CheckBoxFilter { name checked: default }
            ... on HeaderFilter { name }
            ... on SeparatorFilter { name }
            ... on SelectFilter { name values selected: default }
            ... on TriStateFilter { name state: default }
            ... on TextFilter { name text: default }
            ... on SortFilter { name values sorted: default { ascending index } }
            """
        let reply = try await server.run("""
            query($id: LongString!) { source(id: $id) { filters { \(leaf) ... on GroupFilter { name filters { \(leaf) } } } } }
            """, ["id": info.id], as: Reply.self)
        return Self.convert(reply.source.filters)
    }

    /// Filters are addressed by position, so the position becomes the identifier.
    private static func convert(_ filters: [SuwaFilter], prefix: String = "") -> [SourceFilter] {
        filters.enumerated().compactMap { index, filter in
            let control: SourceFilter.Control
            switch filter.type {
            case "HeaderFilter": control = .header
            case "SeparatorFilter": control = .separator
            case "CheckBoxFilter": control = .toggle(filter.checked ?? false)
            case "TriStateFilter": control = .triState(TriState(rawValue: filter.state?.lowercased() ?? "") ?? .ignore)
            case "TextFilter": control = .text(filter.text ?? "")
            case "SelectFilter": control = .select(options: filter.values ?? [], index: filter.selected ?? 0)
            case "SortFilter":
                control = .sort(options: filter.values ?? [], index: filter.sorted?.index ?? 0, ascending: filter.sorted?.ascending ?? false)
            case "GroupFilter": control = .group(convert(filter.filters ?? [], prefix: "\(prefix)\(index)."))
            default: return nil
            }
            return SourceFilter(id: "\(prefix)\(index)", name: filter.name ?? "", control: control)
        }
    }

    static func changes(_ filters: [SourceFilter]) -> [[String: Any]] {
        filters.flatMap { filter -> [[String: Any]] in
            guard let position = filter.id.split(separator: ".").last.flatMap({ Int($0) }) else { return [] }
            switch filter.control {
            case .header, .separator: return []
            case .toggle(let on): return [["position": position, "checkBoxState": on]]
            case .triState(let state): return [["position": position, "triState": state.rawValue.uppercased()]]
            case .text(let text): return [["position": position, "textState": text]]
            case .select(_, let index): return [["position": position, "selectState": index]]
            case .sort(_, let index, let ascending):
                return [["position": position, "sortState": ["index": index, "ascending": ascending] as [String: Any]]]
            case .group(let members): return changes(members).map { ["position": position, "groupChange": $0] }
            }
        }
    }

    // MARK: Manga

    public func details(mangaID: String) async throws -> MangaDetails {
        struct Reply: Decodable { struct Box: Decodable { let manga: SuwaDetails }; let fetchManga: Box }
        let manga = try await server.run("""
            mutation($id: Int!) { fetchManga(input: {id: $id}) { manga {
              id title thumbnailUrl description author artist genre status realUrl
            } } }
            """, ["id": number(mangaID)], as: Reply.self).fetchManga.manga
        func people(_ text: String?) -> [String] {
            (text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let status: PublicationStatus = switch manga.status {
        case "ONGOING": .ongoing
        case "COMPLETED", "PUBLISHING_FINISHED": .completed
        case "ON_HIATUS": .hiatus
        case "CANCELLED": .cancelled
        default: .unknown
        }
        let strips: Set = ["webtoon", "long strip", "manhwa", "manhua"]
        return MangaDetails(
            summary: summary(SuwaManga(id: manga.id, title: manga.title, thumbnailUrl: manga.thumbnailUrl)),
            synopsis: manga.description ?? "", authors: people(manga.author), artists: people(manga.artist), genres: manga.genre,
            status: status, suggestedDirection: manga.genre.contains { strips.contains($0.lowercased()) } ? .webtoon : nil,
            webURL: manga.realUrl.flatMap(URL.init(string:)))
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        struct Reply: Decodable { struct Box: Decodable { let chapters: [SuwaChapter] }; let fetchChapters: Box }
        let chapters = try await server.run("""
            mutation($id: Int!) { fetchChapters(input: {mangaId: $id}) { chapters {
              id name chapterNumber scanlator uploadDate isRead lastPageRead pageCount sourceOrder
            } } }
            """, ["id": number(mangaID)], as: Reply.self).fetchChapters.chapters
        return chapters.sorted { $0.sourceOrder > $1.sourceOrder }.map { chapter in
            let started = chapter.isRead || chapter.lastPageRead > 0
            let uploaded = Double(chapter.uploadDate).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            return ChapterInfo(
                id: "\(chapter.id)", mangaID: mangaID, title: chapter.name, number: chapter.chapterNumber >= 0 ? chapter.chapterNumber : nil,
                group: chapter.scanlator.flatMap { $0.isEmpty ? nil : $0 }, date: uploaded,
                pageCount: chapter.pageCount > 0 ? chapter.pageCount : nil,
                progress: started ? ReadProgress(page: max(0, chapter.lastPageRead), isCompleted: chapter.isRead) : nil)
        }
    }

    public func pages(chapterID: String) async throws -> [ImageRef] {
        struct Reply: Decodable { struct Box: Decodable { let pages: [String] }; let fetchChapterPages: Box }
        let paths = try await server.run("mutation($id: Int!) { fetchChapterPages(input: {chapterId: $id}) { pages } }",
                                         ["id": number(chapterID)], as: Reply.self).fetchChapterPages.pages
        return paths.enumerated().compactMap { index, path in
            server.resolve(path).map { ImageRef(url: $0, chapterID: chapterID, index: index) }
        }
    }

    public func imageData(_ image: ImageRef) async throws -> Data { try await server.image(image.url) }

    public func setProgress(_ progress: ReadProgress, chapterID: String, mangaID: String) async throws {
        var patch: [String: Any] = ["lastPageRead": progress.page]
        if progress.isCompleted { patch["isRead"] = true }
        try await update([chapterID], patch: patch)
    }

    public func setRead(_ isRead: Bool, chapterIDs: [String], mangaID: String) async throws {
        try await update(chapterIDs, patch: isRead ? ["isRead": true] : ["isRead": false, "lastPageRead": 0])
    }

    private func update(_ chapters: [String], patch: [String: Any]) async throws {
        try await server.runIgnoringResult("""
            mutation($ids: [Int!]!, $patch: UpdateChapterPatchInput!) {
              updateChapters(input: {ids: $ids, patch: $patch}) { chapters { id } }
            }
            """, ["ids": chapters.compactMap(Int.init), "patch": patch])
    }

    private func number(_ id: String) throws -> Int {
        guard let value = Int(id) else { throw SourceError.notFound }
        return value
    }
}

private struct SuwaManga: Decodable, Sendable { let id: Int; let title: String; let thumbnailUrl: String? }
private struct SuwaDetails: Decodable, Sendable {
    let id: Int
    let title, status: String
    let thumbnailUrl, description, author, artist, realUrl: String?
    let genre: [String]
}
private struct SuwaChapter: Decodable, Sendable {
    let id: Int
    let name, uploadDate: String
    let chapterNumber: Double
    let scanlator: String?
    let isRead: Bool
    let lastPageRead, pageCount, sourceOrder: Int
}
private struct SuwaFilter: Decodable, Sendable {
    struct Sort: Decodable, Sendable { let ascending: Bool; let index: Int }
    let type: String
    let name, state, text: String?
    let checked: Bool?
    let values: [String]?
    let selected: Int?
    let sorted: Sort?
    let filters: [SuwaFilter]?
}
