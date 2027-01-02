import Foundation
@_exported import struct GRDB.AsyncValueObservation
@_exported import class GRDB.Database
import GRDB
import SourceKit

public enum LibrarySort: String, Codable, Sendable, CaseIterable {
    case title, lastRead, recentlyAdded, latestChapter, unread
}

/// All saved data. Every write is one transaction, so an interruption never leaves half a change.
public final class LibraryStore: Sendable {
    public let database: any DatabaseWriter

    public init(_ database: any DatabaseWriter) throws {
        self.database = database
        try Self.migrator.migrate(database)
    }

    public static func onDisk(at url: URL) throws -> LibraryStore {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try LibraryStore(DatabasePool(path: url.path))
    }

    public static func inMemory() throws -> LibraryStore { try LibraryStore(DatabaseQueue()) }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "manga") { t in
                t.primaryKey("id", .text)
                t.column("sourceID", .text).notNull().indexed()
                t.column("remoteID", .text).notNull()
                t.column("title", .text).notNull()
                t.column("cover", .text)
                t.column("synopsis", .text).notNull()
                t.column("authors", .text).notNull()
                t.column("artists", .text).notNull()
                t.column("genres", .text).notNull()
                t.column("status", .text).notNull()
                t.column("suggestedDirection", .text)
                t.column("webURL", .text)
                t.column("inLibrary", .boolean).notNull().indexed()
                t.column("addedAt", .datetime)
                t.column("refreshedAt", .datetime)
                t.column("lastReadAt", .datetime).indexed()
                t.column("readerSettings", .blob)
                t.column("trackerID", .integer)
            }
            try db.create(table: "chapter") { t in
                t.primaryKey("id", .text)
                t.column("mangaID", .text).notNull().indexed().references("manga", onDelete: .cascade)
                t.column("remoteID", .text).notNull()
                t.column("title", .text).notNull()
                t.column("number", .double)
                t.column("volume", .text)
                t.column("language", .text)
                t.column("scanGroup", .text)
                t.column("date", .datetime)
                t.column("pageCount", .integer)
                t.column("externalURL", .text)
                t.column("position", .integer).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("lastPage", .integer).notNull()
                t.column("readAt", .datetime).indexed()
                t.column("isBookmarked", .boolean).notNull()
                t.column("foundAt", .datetime).indexed()
                t.column("needsSync", .boolean).notNull()
            }
            try db.create(table: "category") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("position", .integer).notNull()
            }
            try db.create(table: "mangaCategory") { t in
                t.primaryKey {
                    t.column("mangaID", .text).references("manga", onDelete: .cascade)
                    t.column("categoryID", .text).references("category", onDelete: .cascade)
                }
            }
            try db.create(table: "download") { t in
                t.primaryKey("chapterID", .text).references("chapter", onDelete: .cascade)
                t.column("state", .text).notNull().indexed()
                t.column("position", .integer).notNull()
                t.column("finishedPages", .integer).notNull()
                t.column("totalPages", .integer).notNull()
                t.column("bytes", .integer).notNull()
                t.column("error", .text)
            }
            // Not tied to chapters: statistics stay correct after a manga is removed.
            try db.create(table: "readingSession") { t in
                t.primaryKey("id", .text)
                t.column("mangaID", .text).notNull()
                t.column("chapterID", .text).notNull()
                t.column("startedAt", .datetime).notNull().indexed()
                t.column("seconds", .double).notNull()
                t.column("pages", .integer).notNull()
            }
            try db.create(table: "server") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("name", .text).notNull()
                t.column("url", .text).notNull()
                t.column("position", .integer).notNull()
                t.column("sources", .text).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "manga") { $0.add(column: "originalCover", .text) }
            try db.alter(table: "category") { $0.add(column: "rule", .text) }
            // Not tied to chapters: a chapter the source lists again later gets its marks back.
            try db.create(table: "pageBookmark") { t in
                t.primaryKey("id", .text)
                t.column("mangaID", .text).notNull().indexed().references("manga", onDelete: .cascade)
                t.column("chapterID", .text).notNull()
                t.column("page", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["chapterID", "page"])
            }
        }
        return migrator
    }

    // MARK: Manga

    /// Saves a search result so it can be opened, without overwriting anything already known about it.
    @discardableResult
    public func remember(_ summary: MangaSummary, from source: SourceID) async throws -> Manga {
        try await database.write { db in
            let new = Manga(source: source, summary: summary)
            if let known = try Manga.fetchOne(db, key: new.id) { return known }
            try new.insert(db)
            return new
        }
    }

    public func manga(_ id: String) async throws -> Manga? {
        try await database.read { try Manga.fetchOne($0, key: id) }
    }

    public func update(_ manga: Manga) async throws {
        try await database.write { try manga.update($0) }
    }

    /// Stores fresh details and chapters. Returns chapters that are new to a manga already in the library.
    @discardableResult
    public func refresh(_ mangaID: String, details: MangaDetails?, chapters: [ChapterInfo], now: Date = Date()) async throws -> [Chapter] {
        try await database.write { db in
            guard var manga = try Manga.fetchOne(db, key: mangaID) else { return [] }
            let isFirstFetch = manga.refreshedAt == nil
            if let details { manga.apply(details) }
            manga.refreshedAt = now
            let known = try Chapter.filter(Column("mangaID") == mangaID).fetchAll(db)
            var knownByID = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
            // A different group's release of a chapter already read isn't unread again.
            let readNumbers = Set(known.filter(\.isRead).compactMap(\.number))
            var seen = Set<String>()
            var found: [Chapter] = []
            for info in chapters {
                var chapter = Chapter(info, manga: manga, position: seen.count)
                guard seen.insert(chapter.id).inserted else { continue }
                if let old = knownByID.removeValue(forKey: chapter.id) {
                    chapter.isRead = old.isRead
                    chapter.lastPage = old.lastPage
                    chapter.readAt = old.readAt
                    chapter.isBookmarked = old.isBookmarked
                    chapter.foundAt = old.foundAt
                    chapter.needsSync = old.needsSync
                    // The server's progress wins unless this device has something newer to send.
                    if let progress = info.progress, !old.needsSync {
                        chapter.isRead = progress.isCompleted
                        chapter.lastPage = progress.isCompleted ? 0 : progress.page
                    }
                    try chapter.update(db)
                } else {
                    if let progress = info.progress {
                        chapter.isRead = progress.isCompleted
                        chapter.lastPage = progress.isCompleted ? 0 : progress.page
                    } else if let number = chapter.number, readNumbers.contains(number) {
                        chapter.isRead = true
                    }
                    if manga.inLibrary, !isFirstFetch, !chapter.isRead {
                        chapter.foundAt = now
                        found.append(chapter)
                    }
                    try chapter.insert(db)
                }
            }
            // An empty reply is more likely a source problem than every chapter vanishing.
            if !seen.isEmpty {
                for gone in knownByID.values {
                    let isKept = try Download.fetchOne(db, key: gone.id)?.state == .done
                    if !isKept { try gone.delete(db) }
                }
            }
            try manga.update(db)
            return found
        }
    }

    public func setInLibrary(_ inLibrary: Bool, manga ids: [String], categories: [String] = [], now: Date = Date()) async throws {
        try await database.write { db in
            for id in ids {
                guard inLibrary else { _ = try Self.removeFromLibrary(db, manga: id); continue }
                guard var manga = try Manga.fetchOne(db, key: id) else { continue }
                if !manga.inLibrary { manga.addedAt = now }
                manga.inLibrary = true
                try manga.update(db)
                // A category in the settings may have been deleted since.
                for category in categories where try LibraryCategory.exists(db, key: category) { try MangaCategory(mangaID: id, categoryID: category).save(db) }
            }
        }
    }

    // MARK: Library

    private static let libraryQuery = """
        SELECT manga.*, IFNULL(c.unread, 0) AS unread, IFNULL(c.downloaded, 0) AS downloaded, IFNULL(c.total, 0) AS total, c.newestChapter
        FROM manga LEFT JOIN (
            SELECT chapter.mangaID, COUNT(*) AS total, SUM(NOT chapter.isRead) AS unread,
                   SUM(IFNULL(download.state = 'done', 0)) AS downloaded, MAX(chapter.date) AS newestChapter
            FROM chapter LEFT JOIN download ON download.chapterID = chapter.id GROUP BY chapter.mangaID
        ) c ON c.mangaID = manga.id
        WHERE manga.inLibrary
        """

    public static func library(_ db: Database) throws -> [ShelfItem] {
        try Row.fetchAll(db, sql: libraryQuery).map { row in
            ShelfItem(manga: try Manga(row: row), unread: row["unread"], downloaded: row["downloaded"], total: row["total"],
                        newestChapter: row["newestChapter"])
        }
    }

    public static func savedIDs(_ db: Database) throws -> Set<String> {
        try String.fetchSet(db, sql: "SELECT id FROM manga WHERE inLibrary")
    }

    public static func sort(_ items: [ShelfItem], by sort: LibrarySort, ascending: Bool) -> [ShelfItem] {
        func byTitle(_ a: ShelfItem, _ b: ShelfItem) -> Bool {
            a.manga.title.localizedStandardCompare(b.manga.title) == .orderedAscending
        }
        func compare<T: Comparable>(_ value: (ShelfItem) -> T) -> [ShelfItem] {
            items.sorted { a, b in
                let (x, y) = (value(a), value(b))
                return x == y ? byTitle(a, b) : (ascending ? x < y : x > y)
            }
        }
        switch sort {
        case .title: return items.sorted { ascending ? byTitle($0, $1) : byTitle($1, $0) }
        case .lastRead: return compare { $0.manga.lastReadAt ?? .distantPast }
        case .recentlyAdded: return compare { $0.manga.addedAt ?? .distantPast }
        case .latestChapter: return compare { $0.newestChapter ?? .distantPast }
        case .unread: return compare(\.unread)
        }
    }

    // MARK: Categories

    public static func categories(_ db: Database) throws -> [LibraryCategory] { try LibraryCategory.order(Column("position")).fetchAll(db) }

    /// LibraryCategory identifiers for each manga.
    public static func memberships(_ db: Database) throws -> [String: Set<String>] {
        try MangaCategory.fetchAll(db).reduce(into: [:]) { $0[$1.mangaID, default: []].insert($1.categoryID) }
    }

    public func saveCategories(_ categories: [LibraryCategory]) async throws {
        try await database.write { db in
            try LibraryCategory.filter(!categories.map(\.id).contains(Column("id"))).deleteAll(db)
            for (index, var category) in categories.enumerated() {
                category.position = index
                try category.save(db)
            }
        }
    }

    public func setCategories(_ categories: Set<String>, for mangaIDs: [String]) async throws {
        try await database.write { db in
            for id in mangaIDs {
                try MangaCategory.filter(Column("mangaID") == id).deleteAll(db)
                for category in categories { try MangaCategory(mangaID: id, categoryID: category).insert(db) }
            }
        }
    }

    // MARK: Chapters

    public static func chapters(_ db: Database, of mangaID: String) throws -> [ChapterItem] {
        let downloads = try Download.fetchAll(
            db, sql: "SELECT download.* FROM download JOIN chapter ON chapter.id = download.chapterID WHERE chapter.mangaID = ?", arguments: [mangaID])
        let byChapter = Dictionary(uniqueKeysWithValues: downloads.map { ($0.chapterID, $0) })
        return try Chapter.filter(Column("mangaID") == mangaID).order(Column("position")).fetchAll(db)
            .map { ChapterItem(chapter: $0, download: byChapter[$0.id]) }
    }

    /// What "Continue" should open: a half-read chapter, or the first unread one after the furthest read.
    public static func resumeChapter(in newestFirst: [Chapter]) -> Chapter? {
        let readable = newestFirst.filter { $0.externalURL == nil }
        if let started = readable.filter(\.isStarted).max(by: { ($0.readAt ?? .distantPast) < ($1.readAt ?? .distantPast) }) { return started }
        if let furthest = readable.firstIndex(where: \.isRead), let next = readable[..<furthest].last(where: { !$0.isRead }) { return next }
        return readable.last { !$0.isRead }
    }

    /// Saves the reading position. `page` is zero-based.
    public func saveProgress(chapterID: String, page: Int, isFinished: Bool, pageCount: Int, needsSync: Bool, now: Date = Date()) async throws {
        try await database.write { db in
            guard var chapter = try Chapter.fetchOne(db, key: chapterID) else { return }
            chapter.pageCount = pageCount
            // Rereading a finished chapter doesn't make it unread.
            chapter.isRead = chapter.isRead || isFinished
            chapter.lastPage = isFinished ? 0 : page
            chapter.readAt = now
            chapter.needsSync = chapter.needsSync || needsSync
            try chapter.update(db)
            if isFinished, let number = chapter.number {
                // Other groups' releases of the same chapter count as read too.
                try db.execute(sql: "UPDATE chapter SET isRead = 1, lastPage = 0 WHERE mangaID = ? AND number = ? AND id <> ? AND NOT isRead",
                               arguments: [chapter.mangaID, number, chapter.id])
            }
            try db.execute(sql: "UPDATE manga SET lastReadAt = ? WHERE id = ?", arguments: [now, chapter.mangaID])
        }
    }

    public func setRead(_ isRead: Bool, chapters ids: [String], needsSync: Bool) async throws {
        try await database.write { db in
            for id in ids {
                try db.execute(sql: "UPDATE chapter SET isRead = ?, lastPage = 0, needsSync = (needsSync OR ?) WHERE id = ?",
                               arguments: [isRead, needsSync, id])
            }
        }
    }

    public func setBookmarked(_ isBookmarked: Bool, chapters ids: [String]) async throws {
        _ = try await database.write { db in
            try Chapter.filter(ids.contains(Column("id"))).updateAll(db, Column("isBookmarked").set(to: isBookmarked))
        }
    }

    public func chaptersNeedingSync() async throws -> [Chapter] {
        try await database.read { try Chapter.filter(Column("needsSync") == true).fetchAll($0) }
    }

    /// Clears the flag only if nothing changed while the update was on its way.
    public func markSynced(_ sent: Chapter) async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE chapter SET needsSync = 0 WHERE id = ? AND isRead = ? AND lastPage = ?",
                           arguments: [sent.id, sent.isRead, sent.lastPage])
        }
    }

    // MARK: Feeds

    private static func feed(_ db: Database, where condition: String, limit: Int) throws -> [FeedItem] {
        let ids = try String.fetchAll(db, sql: "SELECT chapter.id FROM chapter JOIN manga ON manga.id = chapter.mangaID WHERE \(condition) LIMIT ?",
                                      arguments: [limit])
        let chapters = try Dictionary(uniqueKeysWithValues: Chapter.fetchAll(db, keys: ids).map { ($0.id, $0) })
        let manga = try Dictionary(uniqueKeysWithValues: Manga.fetchAll(db, keys: Set(chapters.values.map(\.mangaID))).map { ($0.id, $0) })
        let downloads = try Dictionary(uniqueKeysWithValues: Download.fetchAll(db, keys: ids).map { ($0.chapterID, $0) })
        return ids.compactMap { id in
            guard let chapter = chapters[id], let owner = manga[chapter.mangaID] else { return nil }
            return FeedItem(chapter: chapter, manga: owner, download: downloads[id])
        }
    }

    public static func updates(_ db: Database, limit: Int = 1500) throws -> [FeedItem] {
        try feed(db, where: "manga.inLibrary AND chapter.foundAt IS NOT NULL ORDER BY chapter.foundAt DESC, chapter.position", limit: limit)
    }

    /// New chapters that haven't been read, from the last two weeks.
    public static func unseenUpdates(_ db: Database, now: Date = Date()) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM chapter JOIN manga ON manga.id = chapter.mangaID
            WHERE manga.inLibrary AND NOT chapter.isRead AND chapter.foundAt > ?
            """, arguments: [now.addingTimeInterval(-14 * 86400)]) ?? 0
    }

    /// The latest chapter read in each manga.
    public static func history(_ db: Database, limit: Int = 300) throws -> [FeedItem] {
        try feed(db, where: """
            chapter.readAt IS NOT NULL AND chapter.id = (
                SELECT c.id FROM chapter c WHERE c.mangaID = chapter.mangaID AND c.readAt IS NOT NULL ORDER BY c.readAt DESC, c.id LIMIT 1)
            ORDER BY chapter.readAt DESC
            """, limit: limit)
    }

    /// Forgets when manga were read. Read marks and saved pages stay.
    public func clearHistory() async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE chapter SET readAt = NULL")
            try db.execute(sql: "UPDATE manga SET lastReadAt = NULL")
            try ReadingSession.deleteAll(db)
        }
    }

    // MARK: Statistics

    public func addSession(mangaID: String, chapterID: String, startedAt: Date, seconds: Double, pages: Int) async throws {
        guard seconds >= 1, pages > 0 else { return }
        let session = ReadingSession(id: UUID().uuidString, mangaID: mangaID, chapterID: chapterID, startedAt: startedAt, seconds: seconds, pages: pages)
        try await database.write { try session.insert($0) }
    }

    public static func stats(_ db: Database, calendar: Calendar = .current, now: Date = Date()) throws -> ReadingStats {
        var stats = ReadingStats()
        var chapters = Set<String>(), titles = Set<String>()
        for session in try ReadingSession.fetchAll(db) {
            stats.seconds += session.seconds
            stats.pages += session.pages
            chapters.insert(session.chapterID)
            titles.insert(session.mangaID)
            stats.days[calendar.startOfDay(for: session.startedAt), default: 0] += session.seconds
        }
        stats.chapters = chapters.count
        stats.titles = titles.count
        var run = 0
        var previous: Date?
        for day in stats.days.keys.sorted() {
            let isNextDay = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day
            run = isNextDay ? run + 1 : 1
            stats.longestStreak = max(stats.longestStreak, run)
            previous = day
        }
        // A streak survives until a whole day passes without reading.
        let today = calendar.startOfDay(for: now)
        if let previous, let yesterday = calendar.date(byAdding: .day, value: -1, to: today), previous >= yesterday { stats.currentStreak = run }
        return stats
    }

    // MARK: Downloads

    public func enqueue(_ chapterIDs: [String]) async throws {
        try await database.write { db in
            var position = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM download") ?? 0) + 1
            for id in chapterIDs {
                guard let chapter = try Chapter.fetchOne(db, key: id), chapter.externalURL == nil, !chapter.isOwnFile else { continue }
                if var known = try Download.fetchOne(db, key: id) {
                    guard known.state == .failed || known.state == .paused else { continue }
                    known.state = .queued
                    known.error = nil
                    try known.update(db)
                } else {
                    try Download(chapterID: id, state: .queued, position: position).insert(db)
                    position += 1
                }
            }
        }
    }

    public static func downloadQueue(_ db: Database) throws -> [FeedItem] {
        try feed(db, where: """
            chapter.id IN (SELECT chapterID FROM download WHERE state <> 'done')
            ORDER BY (SELECT position FROM download WHERE chapterID = chapter.id)
            """, limit: 2000)
    }

    public static func savedDownloads(_ db: Database) throws -> [FeedItem] {
        try feed(db, where: "chapter.id IN (SELECT chapterID FROM download WHERE state = 'done') ORDER BY manga.title, chapter.position", limit: 100_000)
    }

    /// Claims the next queued chapter.
    public func startNextDownload() async throws -> Download? {
        try await database.write { db in
            guard var next = try Download.filter(Column("state") == "queued").order(Column("position")).fetchOne(db) else { return nil }
            next.state = .running
            try next.update(db)
            return next
        }
    }

    /// Changes a download if it still exists. Returns false if it was removed meanwhile.
    @discardableResult
    public func updateDownload(_ chapterID: String, _ change: @Sendable @escaping (inout Download) -> Void) async throws -> Bool {
        try await database.write { db in
            guard var download = try Download.fetchOne(db, key: chapterID) else { return false }
            change(&download)
            try download.update(db)
            return true
        }
    }

    public func removeDownloads(_ chapterIDs: [String]) async throws {
        _ = try await database.write { try Download.deleteAll($0, keys: chapterIDs) }
    }

    public func reorderDownloads(_ chapterIDs: [String]) async throws {
        try await database.write { db in
            for (index, id) in chapterIDs.enumerated() {
                try db.execute(sql: "UPDATE download SET position = ? WHERE chapterID = ?", arguments: [index, id])
            }
        }
    }

    /// Puts work back in the queue after the app was closed mid-download.
    public func requeueInterruptedDownloads() async throws {
        try await database.write { try $0.execute(sql: "UPDATE download SET state = 'queued' WHERE state = 'running'") }
    }

    // MARK: Servers

    public static func servers(_ db: Database) throws -> [Server] { try Server.order(Column("position"), Column("name")).fetchAll(db) }

    public func save(_ server: Server) async throws { try await database.write { try server.save($0) } }

    public func deleteServer(_ id: String) async throws { _ = try await database.write { try Server.deleteOne($0, key: id) } }
}

public extension LibraryStore {
    /// Delivers the result now and again after every change that affects it.
    func observe<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) -> AsyncValueObservation<T> {
        ValueObservation.tracking(fetch).values(in: database)
    }

    func read<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await database.read(fetch)
    }
}
