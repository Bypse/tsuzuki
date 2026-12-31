import Foundation
import GRDB
import SourceKit

/// New chapters of one manga that arrived on the same day.
public struct UpdateGroup: Hashable, Sendable, Identifiable {
    public var id: String { "\(day.timeIntervalSince1970)|\(manga.id)" }
    public let day: Date
    public let manga: Manga
    /// Newest first.
    public let items: [FeedItem]
}

public struct FeedDay<Item: Sendable>: Sendable {
    public let day: Date
    public var items: [Item]
}

public enum Feed {
    /// Splits items that are already in date order into days.
    public static func byDay<Item>(_ items: [Item], calendar: Calendar = .current, date: (Item) -> Date?) -> [FeedDay<Item>] {
        var result: [FeedDay<Item>] = []
        for item in items {
            let day = calendar.startOfDay(for: date(item) ?? .distantPast)
            if result.last?.day == day { result[result.count - 1].items.append(item) } else { result.append(FeedDay(day: day, items: [item])) }
        }
        return result
    }

    /// One entry per manga and day, in the order each manga first appears.
    public static func updates(_ items: [FeedItem], calendar: Calendar = .current) -> [FeedDay<UpdateGroup>] {
        byDay(items, calendar: calendar) { $0.chapter.foundAt }.map { day in
            var order: [String] = []
            var groups: [String: [FeedItem]] = [:]
            for item in day.items {
                if groups[item.manga.id] == nil { order.append(item.manga.id) }
                groups[item.manga.id, default: []].append(item)
            }
            return FeedDay(day: day.day, items: order.compactMap { id in
                guard let items = groups[id]?.sorted(by: { $0.chapter.position < $1.chapter.position }), let first = items.first else { return nil }
                return UpdateGroup(day: day.day, manga: first.manga, items: items)
            })
        }
    }

    /// Keeps one release of each numbered chapter: the one in use, or the one from the group that released the most.
    public static func hidingDuplicates(_ items: [ChapterItem]) -> [ChapterItem] {
        let groupSizes = items.reduce(into: [String: Int]()) { $0[$1.chapter.scanGroup ?? "", default: 0] += 1 }
        func rank(_ item: ChapterItem) -> [Int] {
            [item.chapter.isStarted ? 1 : 0, item.isDownloaded ? 1 : 0, item.chapter.isBookmarked ? 1 : 0, item.chapter.externalURL == nil ? 1 : 0,
             groupSizes[item.chapter.scanGroup ?? ""] ?? 0]
        }
        var best: [Double: ChapterItem] = [:]
        for item in items {
            guard let number = item.chapter.number else { continue }
            if let known = best[number], !rank(known).lexicographicallyPrecedes(rank(item)) { continue }
            best[number] = item
        }
        return items.filter { item in item.chapter.number.map { best[$0]?.id == item.id } ?? true }
    }
}

/// What's needed to put reading history back.
public struct HistoryRemoval: Sendable {
    var manga: [String: Date] = [:]
    var chapters: [String: Date] = [:]
}

/// What's needed to put manga back in the library.
public struct LibraryRemoval: Sendable {
    struct Entry: Sendable { let mangaID: String; let addedAt: Date?; let categories: [String]; let found: [String: Date] }
    var entries: [Entry] = []
    public var count: Int { entries.count }
}

extension LibraryStore {
    /// Seconds read per manga.
    public static func readingTimes(_ db: Database) throws -> [String: Double] {
        try Row.fetchAll(db, sql: "SELECT mangaID, SUM(seconds) AS total FROM readingSession GROUP BY mangaID")
            .reduce(into: [:]) { $0[$1["mangaID"]] = $1["total"] }
    }

    /// Chapters whose progress servers haven't received.
    public static func waitingToSync(_ db: Database) throws -> Int { try Chapter.filter(Column("needsSync") == true).fetchCount(db) }

    // MARK: Removing with a way back

    static func clearHistory(_ db: Database, manga id: String) throws -> HistoryRemoval {
        var removed = HistoryRemoval()
        if let date = try Manga.fetchOne(db, key: id)?.lastReadAt { removed.manga[id] = date }
        for chapter in try Chapter.filter(sql: "mangaID = ? AND readAt IS NOT NULL", arguments: [id]).fetchAll(db) { removed.chapters[chapter.id] = chapter.readAt }
        try db.execute(sql: "UPDATE chapter SET readAt = NULL WHERE mangaID = ?", arguments: [id])
        try db.execute(sql: "UPDATE manga SET lastReadAt = NULL WHERE id = ?", arguments: [id])
        return removed
    }

    static func restore(_ db: Database, _ removed: HistoryRemoval) throws {
        // Anything read in the meantime is newer, so it stays.
        for (id, date) in removed.manga { try db.execute(sql: "UPDATE manga SET lastReadAt = ? WHERE id = ? AND lastReadAt IS NULL", arguments: [date, id]) }
        for (id, date) in removed.chapters { try db.execute(sql: "UPDATE chapter SET readAt = ? WHERE id = ? AND readAt IS NULL", arguments: [date, id]) }
    }

    /// Forgets when one manga was read. Read marks and saved pages stay.
    public func removeFromHistory(_ mangaID: String) async throws -> HistoryRemoval {
        try await database.write { try Self.clearHistory($0, manga: mangaID) }
    }

    public func undo(_ removed: HistoryRemoval) async throws { try await database.write { try Self.restore($0, removed) } }

    static func removeFromLibrary(_ db: Database, manga id: String) throws -> LibraryRemoval.Entry? {
        guard var manga = try Manga.fetchOne(db, key: id), manga.inLibrary else { return nil }
        let categories = try MangaCategory.filter(Column("mangaID") == id).fetchAll(db).map(\.categoryID)
        let found = try Chapter.filter(sql: "mangaID = ? AND foundAt IS NOT NULL", arguments: [id]).fetchAll(db)
        manga.inLibrary = false
        try manga.update(db)
        try MangaCategory.filter(Column("mangaID") == id).deleteAll(db)
        try db.execute(sql: "UPDATE chapter SET foundAt = NULL WHERE mangaID = ?", arguments: [id])
        return .init(mangaID: id, addedAt: manga.addedAt, categories: categories,
                     found: Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.foundAt ?? .distantPast) }))
    }

    static func restore(_ db: Database, _ entry: LibraryRemoval.Entry) throws {
        guard var manga = try Manga.fetchOne(db, key: entry.mangaID) else { return }
        manga.inLibrary = true
        manga.addedAt = entry.addedAt
        try manga.update(db)
        for category in entry.categories where try LibraryCategory.exists(db, key: category) {
            try MangaCategory(mangaID: entry.mangaID, categoryID: category).save(db)
        }
        for (id, date) in entry.found { try db.execute(sql: "UPDATE chapter SET foundAt = ? WHERE id = ?", arguments: [date, id]) }
    }

    public func removeFromLibrary(_ ids: [String]) async throws -> LibraryRemoval {
        try await database.write { db in LibraryRemoval(entries: try ids.compactMap { try Self.removeFromLibrary(db, manga: $0) }) }
    }

    public func undo(_ removed: LibraryRemoval) async throws {
        try await database.write { db in for entry in removed.entries { try Self.restore(db, entry) } }
    }
}
