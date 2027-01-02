import Foundation
import GRDB
import SourceKit

/// A single page someone marked. `page` is zero-based.
public struct PageBookmark: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "pageBookmark"
    public var id: String
    public var mangaID: String
    public var chapterID: String
    public var page: Int
    public var createdAt: Date

    public init(id: String = UUID().uuidString, mangaID: String, chapterID: String, page: Int, createdAt: Date = Date()) {
        (self.id, self.mangaID, self.chapterID, self.page, self.createdAt) = (id, mangaID, chapterID, page, createdAt)
    }
}

public struct BookmarkedPage: Hashable, Sendable, Identifiable {
    public var id: String { bookmark.id }
    public let bookmark: PageBookmark
    public let manga: Manga
    /// Nil when the source no longer has the chapter.
    public let chapter: Chapter?
}

extension LibraryStore {
    /// Marked pages in reading order, with the manga marked most recently first.
    public static func bookmarkedPages(_ db: Database, of mangaID: String? = nil) throws -> [BookmarkedPage] {
        let marks = try mangaID.map { try PageBookmark.filter(Column("mangaID") == $0).fetchAll(db) } ?? PageBookmark.fetchAll(db)
        let manga = try Dictionary(uniqueKeysWithValues: Manga.fetchAll(db, keys: Set(marks.map(\.mangaID))).map { ($0.id, $0) })
        let chapters = try Dictionary(uniqueKeysWithValues: Chapter.fetchAll(db, keys: Set(marks.map(\.chapterID))).map { ($0.id, $0) })
        let latest = marks.reduce(into: [String: Date]()) { $0[$1.mangaID] = max($0[$1.mangaID] ?? .distantPast, $1.createdAt) }
        return marks.sorted { a, b in
            if a.mangaID != b.mangaID {
                let (x, y) = (latest[a.mangaID] ?? .distantPast, latest[b.mangaID] ?? .distantPast)
                return x == y ? a.mangaID < b.mangaID : x > y
            }
            // Position 0 is the newest chapter. Chapters that are gone come last.
            let (x, y) = (chapters[a.chapterID]?.position ?? -1, chapters[b.chapterID]?.position ?? -1)
            return x == y ? (a.chapterID, a.page) < (b.chapterID, b.page) : x > y
        }.compactMap { mark in manga[mark.mangaID].map { BookmarkedPage(bookmark: mark, manga: $0, chapter: chapters[mark.chapterID]) } }
    }

    /// Does nothing if the page is already marked.
    public func add(_ bookmarks: [PageBookmark]) async throws {
        try await database.write { db in for mark in bookmarks { try Self.add(db, mark) } }
    }

    static func add(_ db: Database, _ mark: PageBookmark) throws {
        guard try Manga.exists(db, key: mark.mangaID), try !PageBookmark.exists(db, key: mark.id),
              try PageBookmark.filter(Column("chapterID") == mark.chapterID && Column("page") == mark.page).isEmpty(db) else { return }
        try mark.insert(db)
    }

    public func removePageBookmarks(_ ids: [String]) async throws {
        _ = try await database.write { try PageBookmark.deleteAll($0, keys: ids) }
    }

    /// Moves marks along with a migration. Returns them as they were.
    static func moveBookmarks(_ db: Database, from oldID: String, to newID: String) throws -> [PageBookmark] {
        let old = try Dictionary(uniqueKeysWithValues: Chapter.filter(Column("mangaID") == oldID).fetchAll(db).map { ($0.id, $0) })
        let new = try Dictionary(Chapter.filter(Column("mangaID") == newID).order(Column("position")).fetchAll(db)
            .compactMap { chapter in Migration.key(chapter).map { ($0, chapter) } }, uniquingKeysWith: { first, _ in first })
        var moved: [PageBookmark] = []
        for var mark in try PageBookmark.filter(Column("mangaID") == oldID).fetchAll(db) {
            guard let chapter = old[mark.chapterID], let key = Migration.key(chapter), let match = new[key] else { continue }
            let page = Migration.page(mark.page, of: chapter.pageCount, in: match.pageCount)
            guard try PageBookmark.filter(Column("chapterID") == match.id && Column("page") == page).isEmpty(db) else { continue }
            moved.append(mark)
            (mark.mangaID, mark.chapterID, mark.page) = (newID, match.id, page)
            try mark.update(db)
        }
        return moved
    }

    // MARK: Covers

    /// Uses another picture as a manga's cover, or the source's own again when nil.
    public func setCover(_ cover: ImageRef?, for mangaID: String) async throws {
        try await database.write { db in
            guard var manga = try Manga.fetchOne(db, key: mangaID) else { return }
            if let cover {
                if !manga.hasCustomCover { manga.originalCover = manga.cover }
                manga.cover = cover
            } else if manga.hasCustomCover {
                manga.cover = manga.originalCover
                manga.originalCover = nil
            }
            try manga.update(db)
        }
    }

    /// File names of covers chosen from pages.
    public static func customCovers(_ db: Database) throws -> [String] {
        try Manga.filter(sql: "cover LIKE '%custom%'").fetchAll(db)
            .filter(\.hasCustomCover).compactMap { $0.cover?.url.lastPathComponent }
    }

    public static func isEmpty(_ db: Database) throws -> Bool { try Manga.fetchCount(db) == 0 }

    /// Forgets a manga, with its chapters, progress and bookmarks. Reading statistics stay.
    public func delete(manga id: String) async throws { _ = try await database.write { try Manga.deleteOne($0, key: id) } }
}
