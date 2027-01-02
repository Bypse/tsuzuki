import Foundation
import GRDB
import SourceKit

/// How well two versions of a manga line up.
public struct MigrationPreview: Hashable, Sendable {
    public var oldChapters = 0
    public var newChapters = 0
    /// Different chapters read in the old version, and how many of those the new one has.
    public var read = 0
    public var matchedRead = 0
}

/// What's needed to take a migration back.
public struct MigrationRecord: Sendable {
    let old: LibraryRemoval.Entry?
    let history: HistoryRemoval
    let target: Manga
    let targetCategories: [String]
    let chapters: [Chapter]
    let sessions: [String]
    let oldID: String
    let needsSync: Bool
    let bookmarks: [PageBookmark]
}

public enum Migration {
    /// Chapters are the same when their numbers match, or their titles if they have no number.
    static func key(_ chapter: Chapter) -> String? {
        if let number = chapter.number { return "#\(number)" }
        let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return title.isEmpty ? nil : title
    }

    /// The most complete progress for each chapter, across releases by different groups.
    static func progress(_ chapters: [Chapter]) -> [String: Chapter] {
        chapters.reduce(into: [:]) { result, chapter in
            guard let key = key(chapter) else { return }
            guard var known = result[key] else { result[key] = chapter; return }
            if chapter.lastPage > known.lastPage { (known.lastPage, known.pageCount) = (chapter.lastPage, chapter.pageCount) }
            known.isRead = known.isRead || chapter.isRead
            known.isBookmarked = known.isBookmarked || chapter.isBookmarked
            known.readAt = [known.readAt, chapter.readAt].compactMap(\.self).max()
            result[key] = known
        }
    }

    public static func preview(from old: [Chapter], to new: [Chapter]) -> MigrationPreview {
        let read = Set(old.filter(\.isRead).compactMap(key))
        return MigrationPreview(oldChapters: Set(old.map { key($0) ?? $0.id }).count, newChapters: Set(new.map { key($0) ?? $0.id }).count,
                                read: read.count, matchedRead: read.intersection(new.compactMap(key)).count)
    }

    /// The same place in a chapter that may be cut into a different number of pages.
    static func page(_ page: Int, of oldCount: Int?, in newCount: Int?) -> Int {
        guard let newCount, newCount > 0 else { return page }
        guard let oldCount, oldCount > 0, oldCount != newCount else { return min(page, newCount - 1) }
        return min(newCount - 1, Int((Double(page) / Double(oldCount) * Double(newCount)).rounded()))
    }
}

extension LibraryStore {
    /// Moves a manga's place in the library to another version of it. Either all of it happens or none of it does.
    public func migrate(from oldID: String, to newID: String, needsSync: Bool, now: Date = Date()) async throws -> MigrationRecord {
        try await database.write { db in
            guard oldID != newID, let old = try Manga.fetchOne(db, key: oldID), var target = try Manga.fetchOne(db, key: newID) else {
                throw SourceError.notFound
            }
            let before = target
            let categories = try MangaCategory.filter(Column("mangaID") == oldID).fetchAll(db).map(\.categoryID)
            let targetCategories = try MangaCategory.filter(Column("mangaID") == newID).fetchAll(db).map(\.categoryID)
            let progress = Migration.progress(try Chapter.filter(Column("mangaID") == oldID).fetchAll(db))

            var changed: [Chapter] = []
            for var chapter in try Chapter.filter(Column("mangaID") == newID).fetchAll(db) {
                guard let key = Migration.key(chapter), let known = progress[key] else { continue }
                let unchanged = chapter
                if known.lastPage > 0, chapter.lastPage == 0, !chapter.isRead {
                    chapter.lastPage = Migration.page(known.lastPage, of: known.pageCount, in: chapter.pageCount)
                }
                if known.isRead, !chapter.isRead { chapter.isRead = true }
                chapter.isBookmarked = chapter.isBookmarked || known.isBookmarked
                chapter.readAt = [chapter.readAt, known.readAt].compactMap(\.self).max()
                if needsSync, chapter.isRead != unchanged.isRead || chapter.lastPage != unchanged.lastPage { chapter.needsSync = true }
                guard chapter != unchanged else { continue }
                changed.append(unchanged)
                try chapter.update(db)
            }

            target.inLibrary = true
            target.addedAt = [before.inLibrary ? before.addedAt : nil, old.addedAt].compactMap(\.self).min() ?? now
            target.lastReadAt = [target.lastReadAt, old.lastReadAt].compactMap(\.self).max()
            target.readerSettings = target.readerSettings ?? old.readerSettings
            target.trackerID = target.trackerID ?? old.trackerID
            try target.update(db)
            for category in categories { try MangaCategory(mangaID: newID, categoryID: category).save(db) }

            let bookmarks = try Self.moveBookmarks(db, from: oldID, to: newID)
            let sessions = try String.fetchAll(db, sql: "SELECT id FROM readingSession WHERE mangaID = ?", arguments: [oldID])
            try db.execute(sql: "UPDATE readingSession SET mangaID = ? WHERE mangaID = ?", arguments: [newID, oldID])
            // The old version keeps its read marks, but history should show this manga once.
            return MigrationRecord(old: try Self.removeFromLibrary(db, manga: oldID), history: try Self.clearHistory(db, manga: oldID), target: before,
                                   targetCategories: targetCategories, chapters: changed, sessions: sessions, oldID: oldID, needsSync: needsSync,
                                   bookmarks: bookmarks)
        }
    }

    public func undo(_ record: MigrationRecord) async throws {
        try await database.write { db in
            let newID = record.target.id
            if var target = try Manga.fetchOne(db, key: newID) {
                target.inLibrary = record.target.inLibrary
                target.addedAt = record.target.addedAt
                target.lastReadAt = record.target.lastReadAt
                target.readerSettings = record.target.readerSettings
                target.trackerID = record.target.trackerID
                try target.update(db)
            }
            for old in record.chapters {
                guard var chapter = try Chapter.fetchOne(db, key: old.id) else { continue }
                (chapter.isRead, chapter.lastPage, chapter.isBookmarked, chapter.readAt) = (old.isRead, old.lastPage, old.isBookmarked, old.readAt)
                // Progress that already reached the server has to be corrected there too.
                chapter.needsSync = old.needsSync || record.needsSync
                try chapter.update(db)
            }
            try MangaCategory.filter(Column("mangaID") == newID).deleteAll(db)
            for category in record.targetCategories { try MangaCategory(mangaID: newID, categoryID: category).save(db) }
            for mark in record.bookmarks where try PageBookmark.exists(db, key: mark.id) { try mark.update(db) }
            for id in record.sessions { try db.execute(sql: "UPDATE readingSession SET mangaID = ? WHERE id = ?", arguments: [record.oldID, id]) }
            if let entry = record.old { try Self.restore(db, entry) }
            try Self.restore(db, record.history)
        }
    }
}
