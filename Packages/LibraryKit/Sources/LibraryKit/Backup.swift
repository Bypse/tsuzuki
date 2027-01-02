import Foundation
import GRDB
import SourceKit

/// Everything worth keeping, apart from passwords, keys and downloaded files.
public struct Backup: Codable, Sendable {
    public static let currentVersion = 1
    public var version = Backup.currentVersion
    public var createdAt: Date
    public var manga: [Manga]
    public var chapters: [Chapter]
    public var categories: [LibraryCategory]
    public var memberships: [String: Set<String>]
    public var sessions: [ReadingSession]
    public var servers: [Server]
    /// Missing in backups made before version 1.2.
    public var pageBookmarks: [PageBookmark]?
    /// App settings, encoded by the app.
    public var settings: Data?

    public enum Problem: Error, LocalizedError {
        case unreadable, tooNew
        public var errorDescription: String? {
            switch self {
            case .unreadable: "This file isn't a Tsuzuki backup, or it's damaged."
            case .tooNew: "This backup was made by a newer version of Tsuzuki. Update the app, then try again."
            }
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> Backup {
        struct Version: Decodable { let version: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let version = try? decoder.decode(Version.self, from: data).version else { throw Problem.unreadable }
        guard version <= currentVersion else { throw Problem.tooNew }
        do { return try decoder.decode(Backup.self, from: data) } catch { throw Problem.unreadable }
    }
}

/// Backups the app makes by itself, named so they sort by date.
public enum BackupSchedule: String, Codable, CaseIterable, Sendable {
    case off, daily, weekly

    static let prefix = "Tsuzuki automatic "

    public static func fileName(_ date: Date) -> String {
        "\(prefix)\(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))).json"
    }

    /// Files this app made by itself, newest first. Anything else in the folder is left alone.
    public static func automatic(_ names: [String]) -> [String] { names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.sorted(by: >) }

    public static func expired(_ names: [String], keeping count: Int = 5) -> [String] { Array(automatic(names).dropFirst(count)) }

    public func isDue(last: Date?, now: Date = Date()) -> Bool {
        guard self != .off else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= (self == .daily ? 1 : 7) * 86400 - 3600
    }
}

public extension LibraryStore {
    func makeBackup(settings: Data? = nil, now: Date = Date()) async throws -> Backup {
        try await database.read { db in
            // Manga that were only looked at aren't worth saving.
            var manga = try Manga.filter(sql: "inLibrary OR lastReadAt IS NOT NULL OR id IN (SELECT mangaID FROM pageBookmark)").fetchAll(db)
            // Chosen covers are pictures on this device, which a backup doesn't contain.
            for index in manga.indices where manga[index].hasCustomCover {
                (manga[index].cover, manga[index].originalCover) = (manga[index].originalCover, nil)
            }
            let ids = Set(manga.map(\.id))
            return Backup(
                createdAt: now, manga: manga, chapters: try Chapter.fetchAll(db).filter { ids.contains($0.mangaID) },
                categories: try Self.categories(db), memberships: try Self.memberships(db),
                sessions: try ReadingSession.fetchAll(db), servers: try Self.servers(db),
                pageBookmarks: try PageBookmark.fetchAll(db), settings: settings)
        }
    }

    /// Adds a backup to what's already here. Nothing is deleted, and read chapters stay read.
    func restore(_ backup: Backup) async throws {
        try await database.write { db in
            for server in backup.servers where try !Server.exists(db, key: server.id) { try server.insert(db) }
            for category in backup.categories where try !LibraryCategory.exists(db, key: category.id) { try category.insert(db) }
            for saved in backup.manga {
                guard var known = try Manga.fetchOne(db, key: saved.id) else { try saved.insert(db); continue }
                known.inLibrary = known.inLibrary || saved.inLibrary
                known.addedAt = [known.addedAt, saved.addedAt].compactMap(\.self).min()
                known.lastReadAt = [known.lastReadAt, saved.lastReadAt].compactMap(\.self).max()
                known.readerSettings = known.readerSettings ?? saved.readerSettings
                known.trackerID = known.trackerID ?? saved.trackerID
                try known.update(db)
            }
            for saved in backup.chapters {
                guard var known = try Chapter.fetchOne(db, key: saved.id) else {
                    if try Manga.exists(db, key: saved.mangaID) { try saved.insert(db) }
                    continue
                }
                if (saved.readAt ?? .distantPast) > (known.readAt ?? .distantPast) {
                    known.readAt = saved.readAt
                    known.lastPage = saved.lastPage
                }
                known.isRead = known.isRead || saved.isRead
                known.isBookmarked = known.isBookmarked || saved.isBookmarked
                known.foundAt = known.foundAt ?? saved.foundAt
                try known.update(db)
            }
            for (manga, categories) in backup.memberships where try Manga.exists(db, key: manga) {
                for category in categories where try LibraryCategory.exists(db, key: category) {
                    try MangaCategory(mangaID: manga, categoryID: category).save(db)
                }
            }
            for mark in backup.pageBookmarks ?? [] { try Self.add(db, mark) }
            for session in backup.sessions { try session.save(db) }
        }
    }
}
