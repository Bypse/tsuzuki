import Foundation
import GRDB
import SourceKit
import Testing
@testable import LibraryKit

private let start = Date(timeIntervalSince1970: 1_700_000_000)

@Suite struct LibraryTests {
    let store: LibraryStore
    init() throws { store = try .inMemory() }

    private func info(_ number: Double, _ group: String = "A", progress: ReadProgress? = nil) -> ChapterInfo {
        ChapterInfo(id: "\(number)\(group)", mangaID: "m", title: "", number: number, group: group, progress: progress)
    }

    private func addManga(_ chapters: [ChapterInfo], id: String = "m") async throws -> Manga {
        let manga = try await store.remember(MangaSummary(id: id, title: "Title \(id)"), from: .mangaDex)
        try await store.setInLibrary(true, manga: [manga.id], now: start)
        try await store.refresh(manga.id, details: nil, chapters: chapters, now: start)
        return manga
    }

    private func chapters(_ manga: Manga) async throws -> [Chapter] {
        try await store.database.read { try LibraryStore.chapters($0, of: manga.id).map(\.chapter) }
    }

    @Test func onlyLaterChaptersCountAsUpdates() async throws {
        let manga = try await addManga([info(2), info(1)])
        #expect(try await store.database.read { try LibraryStore.updates($0) }.isEmpty)
        let found = try await store.refresh(manga.id, details: nil, chapters: [info(3), info(2), info(1)], now: start + 60)
        #expect(found.map(\.number) == [3])
        #expect(try await store.database.read { try LibraryStore.updates($0) }.map(\.chapter.number) == [3])
    }

    @Test func smartRules() throws {
        func item(unread: Int, total: Int, _ change: (inout Manga) -> Void = { _ in }) -> ShelfItem {
            var manga = Manga(source: .mangaDex, summary: MangaSummary(id: "m", title: "M"))
            change(&manga)
            return ShelfItem(manga: manga, unread: unread, downloaded: 0, total: total, newestChapter: start - 3 * 86400)
        }
        func matches(_ conditions: Set<SmartRule.Condition>, _ item: ShelfItem) -> Bool { SmartRule(conditions: conditions).matches(item, now: start) }
        #expect(matches([.almostFinished], item(unread: 2, total: 10)) && !matches([.almostFinished], item(unread: 3, total: 10)))
        #expect(!matches([.almostFinished], item(unread: 0, total: 10)) && matches([.caughtUp], item(unread: 0, total: 10)))
        #expect(!matches([.caughtUp], item(unread: 0, total: 0)) && !matches([.almostFinished], item(unread: 0, total: 0)))
        let old = item(unread: 5, total: 10) { $0.lastReadAt = start - 31 * 86400 }, recent = item(unread: 5, total: 10) { $0.lastReadAt = start - 86400 }
        #expect(matches([.notReadLately, .unread], old) && !matches([.notReadLately], recent) && !matches([.notReadLately, .caughtUp], old))
        #expect(matches([.newChapters], old) && !matches([.notStarted], old) && matches([.notStarted], item(unread: 4, total: 4)))
        let drama = item(unread: 1, total: 1) { $0.genres = ["Drama"] }
        #expect(SmartRule(genre: "drama").matches(drama) && !SmartRule(genre: "Action").matches(drama))
        #expect(!SmartRule().matches(drama) && !SmartRule(sourceID: "files").matches(drama))
        let rule = SmartRule(conditions: [.unread, .completed], genre: "Drama")
        #expect(try JSONDecoder().decode(SmartRule.self, from: JSONEncoder().encode(rule)) == rule)
        #expect(try JSONDecoder().decode(SmartRule.self, from: Data(#"{"conditions": ["unread", "later"]}"#.utf8)) == SmartRule(conditions: [.unread]))
    }

    @Test func pageBookmarksSurviveBackupsAndMigration() async throws {
        let old = try await addManga([info(2), info(1)]), new = try await addManga([info(1, "B")], id: "n")
        let (first, second) = (PageBookmark(mangaID: old.id, chapterID: "mangadex|1.0A", page: 3), PageBookmark(mangaID: old.id, chapterID: "mangadex|2.0A", page: 1))
        try await store.add([second, first])
        try await store.add([PageBookmark(mangaID: old.id, chapterID: "mangadex|1.0A", page: 3)]) // Already marked.
        func marks() async throws -> [PageBookmark] { try await store.read { try LibraryStore.bookmarkedPages($0) }.map(\.bookmark) }
        let before = try await marks()
        #expect(before.map(\.id) == [first.id, second.id])
        let rule = SmartRule(conditions: [.unread])
        try await store.saveCategories([LibraryCategory(name: "Later", position: 0, rule: rule)])
        try await store.setCover(ImageRef(url: URL(string: "cover://custom/a.jpg")!), for: old.id)

        let backup = try Backup.decode(try await store.makeBackup().encoded())
        #expect(backup.manga.allSatisfy { !$0.hasCustomCover })
        let other = try LibraryStore.inMemory()
        try await other.restore(backup)
        #expect(try await other.read { try LibraryStore.bookmarkedPages($0) }.count == 2)
        #expect(try await other.read { try LibraryStore.categories($0) }.map(\.rule) == [rule])

        // Only the chapter the new version has can move.
        let record = try await store.migrate(from: old.id, to: new.id, needsSync: false)
        #expect(Set(try await marks().map { [$0.mangaID, $0.chapterID] }) == [[new.id, "mangadex|1.0B"], [old.id, "mangadex|2.0A"]])
        try await store.undo(record)
        #expect(try await marks().map(\.chapterID) == before.map(\.chapterID))
        try await store.delete(manga: old.id)
        #expect(try await marks().isEmpty)
    }

    @Test func oldBackupsWithoutBookmarksStillOpen() async throws {
        _ = try await addManga([info(1)])
        var json = try #require(try JSONSerialization.jsonObject(with: try await store.makeBackup().encoded()) as? [String: Any])
        json["pageBookmarks"] = nil
        #expect(try Backup.decode(JSONSerialization.data(withJSONObject: json)).pageBookmarks == nil)
    }

    @Test func chosenCoversOutlastRefreshes() async throws {
        let manga = try await addManga([info(1)])
        func refresh(_ name: String) async throws {
            let cover = ImageRef(url: URL(string: "https://a.test/\(name)")!)
            try await store.refresh(manga.id, details: MangaDetails(summary: MangaSummary(id: "m", title: "M", cover: cover)), chapters: [info(1)])
        }
        func cover() async throws -> String? { try await store.manga(manga.id)?.cover?.url.lastPathComponent }
        try await refresh("old")
        try await store.setCover(ImageRef(url: URL(string: "cover://custom/mine")!), for: manga.id)
        try await store.setCover(ImageRef(url: URL(string: "cover://custom/mine2")!), for: manga.id)
        try await refresh("new")
        #expect(try await cover() == "mine2")
        try await store.setCover(nil, for: manga.id)
        #expect(try await cover() == "new")
    }

    @Test func libraryFromVersionOneOpens() async throws {
        let queue = try DatabaseQueue()
        try LibraryStore.migrator.migrate(queue, upTo: "v1")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO manga (id, sourceID, remoteID, title, cover, synopsis, authors, artists, genres, status, inLibrary)
                VALUES ('mangadex|m', 'mangadex', 'm', 'Old', '{"url":"https://a.test/c"}', '', '[]', '[]', '[]', 'ongoing', 1);
                INSERT INTO category (id, name, position) VALUES ('c', 'Mine', 0);
                INSERT INTO mangaCategory (mangaID, categoryID) VALUES ('mangadex|m', 'c');
                """)
        }
        let store = try LibraryStore(queue)
        #expect(try await store.read { try LibraryStore.library($0) }.map(\.manga.title) == ["Old"])
        #expect(try await store.manga("mangadex|m")?.cover?.url.absoluteString == "https://a.test/c")
        #expect(try await store.read { try LibraryStore.categories($0) }.map(\.name) == ["Mine"])
        #expect(try await store.read { try LibraryStore.memberships($0) } == ["mangadex|m": ["c"]])
    }

    @Test func ownFilesAreNeverDownloaded() async throws {
        let manga = try await store.remember(MangaSummary(id: "Mine", title: "Mine"), from: .files)
        try await store.refresh(manga.id, details: nil, chapters: [ChapterInfo(id: "Mine/1.cbz", mangaID: "Mine", title: "1")])
        try await store.enqueue(["files|Mine/1.cbz"])
        #expect(try await store.read { try LibraryStore.downloadQueue($0) }.isEmpty)
    }

    @Test func refreshKeepsProgressAndIgnoresEmptyReplies() async throws {
        let manga = try await addManga([info(2), info(1)])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 4, isFinished: false, pageCount: 20, needsSync: false, now: start)
        try await store.refresh(manga.id, details: nil, chapters: [info(1)])
        #expect(try await chapters(manga).map(\.lastPage) == [4])
        try await store.refresh(manga.id, details: nil, chapters: [])
        #expect(try await chapters(manga).count == 1)
    }

    @Test func keepsDownloadedChaptersThatVanish() async throws {
        let manga = try await addManga([info(2), info(1)])
        try await store.enqueue(["mangadex|1.0A"])
        try await store.updateDownload("mangadex|1.0A") { $0.state = .done }
        try await store.refresh(manga.id, details: nil, chapters: [info(3)])
        #expect(Set(try await chapters(manga).map(\.number)) == [3, 1])
    }

    @Test func finishingMarksOtherReleasesRead() async throws {
        let manga = try await addManga([info(2), info(1, "B"), info(1)])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 19, isFinished: true, pageCount: 20, needsSync: false)
        #expect(try await chapters(manga).filter(\.isRead).count == 2)
        // A third group's release arrives later.
        let found = try await store.refresh(manga.id, details: nil, chapters: [info(2), info(1, "C"), info(1, "B"), info(1)])
        #expect(found.isEmpty)
    }

    @Test func unsentProgressBeatsTheServer() async throws {
        let manga = try await addManga([info(1)])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 9, isFinished: false, pageCount: 20, needsSync: true)
        let stale = [info(1, progress: .init(page: 2, isCompleted: false))]
        try await store.refresh(manga.id, details: nil, chapters: stale)
        let mine = try #require(try await chapters(manga).first)
        #expect(mine.lastPage == 9)
        try await store.markSynced(mine)
        try await store.refresh(manga.id, details: nil, chapters: stale)
        #expect(try await chapters(manga).first?.lastPage == 2)
    }

    @Test func choosesWhereToResume() async throws {
        let manga = try await addManga([info(4), info(3), info(2), info(1)])
        #expect(LibraryStore.resumeChapter(in: try await chapters(manga))?.number == 1)
        try await store.setRead(true, chapters: ["mangadex|2.0A"], needsSync: false)
        #expect(LibraryStore.resumeChapter(in: try await chapters(manga))?.number == 3)
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 3, isFinished: false, pageCount: 9, needsSync: false)
        #expect(LibraryStore.resumeChapter(in: try await chapters(manga))?.number == 1)
        try await store.setRead(true, chapters: try await chapters(manga).map(\.id), needsSync: false)
        #expect(LibraryStore.resumeChapter(in: try await chapters(manga)) == nil)
    }

    @Test func countsAndSortsLibrary() async throws {
        _ = try await addManga([info(1), info(2)], id: "b")
        _ = try await store.remember(MangaSummary(id: "z", title: "Not saved"), from: .mangaDex)
        let empty = try await addManga([], id: "a")
        try await store.setRead(true, chapters: ["mangadex|1.0A"], needsSync: false)
        let items = try await store.database.read { try LibraryStore.library($0) }
        #expect(items.count == 2)
        #expect(LibraryStore.sort(items, by: .title, ascending: true).first?.id == empty.id)
        let top = try #require(LibraryStore.sort(items, by: .unread, ascending: false).first)
        #expect(top.unread == 1 && top.total == 2)
    }

    @Test func historyShowsEachMangaOnce() async throws {
        let manga = try await addManga([info(2), info(1)])
        for (index, id) in ["mangadex|1.0A", "mangadex|2.0A"].enumerated() {
            try await store.saveProgress(chapterID: id, page: 1, isFinished: false, pageCount: 9, needsSync: false, now: start + Double(index))
        }
        #expect(try await store.database.read { try LibraryStore.history($0) }.map(\.chapter.number) == [2])
        _ = try await store.removeFromHistory(manga.id)
        #expect(try await store.database.read { try LibraryStore.history($0) }.isEmpty)
        #expect(try await chapters(manga).allSatisfy { $0.lastPage == 1 })
    }

    @Test func downloadsRunInOrderAndRecover() async throws {
        _ = try await addManga([info(2), info(1)])
        try await store.enqueue(["mangadex|1.0A", "mangadex|2.0A", "missing"])
        try await store.reorderDownloads(["mangadex|2.0A", "mangadex|1.0A"])
        #expect(try await store.startNextDownload()?.chapterID == "mangadex|2.0A")
        try await store.requeueInterruptedDownloads()
        #expect(try await store.startNextDownload()?.chapterID == "mangadex|2.0A")
        #expect(try await store.startNextDownload()?.chapterID == "mangadex|1.0A")
        #expect(try await store.startNextDownload() == nil)
        #expect(try await store.database.read { try LibraryStore.downloadQueue($0) }.count == 2)
        #expect(try await !store.updateDownload("missing") { $0.state = .done })
    }

    @Test func computesStreaks() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        for day in [0, 1, 2, 5, 6] {
            try await store.addSession(mangaID: "m", chapterID: "\(day)", startedAt: start + Double(day) * 86400, seconds: 60, pages: 5)
        }
        try await store.addSession(mangaID: "m", chapterID: "skip", startedAt: start, seconds: 0.2, pages: 1)
        let stats = try await store.database.read { [calendar] in try LibraryStore.stats($0, calendar: calendar, now: start + 7 * 86400) }
        #expect(stats.longestStreak == 3 && stats.currentStreak == 2 && stats.chapters == 5 && stats.seconds == 300)
        let later = try await store.database.read { [calendar] in try LibraryStore.stats($0, calendar: calendar, now: start + 9 * 86400) }
        #expect(later.currentStreak == 0)
    }

    @Test func backupSurvivesARoundTrip() async throws {
        let manga = try await addManga([info(2), info(1)])
        let category = LibraryCategory(name: "Favorites", position: 0)
        try await store.saveCategories([category])
        try await store.setCategories([category.id], for: [manga.id])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 5, isFinished: false, pageCount: 9, needsSync: false, now: start)
        try await store.save(Server(kind: .komga, name: "Home", url: URL(string: "http://nas")!))
        let data = try await store.makeBackup(now: start).encoded()

        let other = try LibraryStore.inMemory()
        for _ in 0..<2 { try await other.restore(Backup.decode(data)) } // Restoring twice must be harmless.
        let copy = try await other.makeBackup(now: start)
        #expect(copy.manga == (try await store.makeBackup(now: start)).manga)
        #expect(copy.chapters.count == 2 && copy.chapters.contains { $0.lastPage == 5 && $0.readAt == start })
        #expect(copy.memberships == [manga.id: [category.id]] && copy.servers.count == 1)
    }

    @Test func rejectsForeignAndNewerBackups() {
        #expect(throws: Backup.Problem.unreadable) { try Backup.decode(Data("{}".utf8)) }
        #expect(throws: Backup.Problem.tooNew) { try Backup.decode(Data(#"{"version": 99}"#.utf8)) }
    }
}

@Suite struct ShelfToolsTests {
    let store: LibraryStore
    let calendar: Calendar
    init() throws {
        store = try .inMemory()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        self.calendar = calendar
    }

    private func info(_ number: Double?, _ group: String = "A", title: String = "", date: Date? = nil, pages: Int? = nil) -> ChapterInfo {
        ChapterInfo(id: "\(number ?? -1)\(group)\(title)", mangaID: "m", title: title, number: number, group: group, date: date, pageCount: pages)
    }

    private func add(_ id: String, _ chapters: [ChapterInfo], source: SourceID = .mangaDex, inLibrary: Bool = true) async throws -> Manga {
        let manga = try await store.remember(MangaSummary(id: id, title: "Title \(id)"), from: source)
        if inLibrary { try await store.setInLibrary(true, manga: [manga.id], now: start) }
        try await store.refresh(manga.id, details: nil, chapters: chapters, now: start)
        return manga
    }

    private func chapters(_ id: String) async throws -> [Chapter] {
        try await store.database.read { try LibraryStore.chapters($0, of: id).map(\.chapter) }
    }

    @Test func updatesGroupByDayAndManga() async throws {
        let a = try await add("a", [info(1)]), b = try await add("b", [info(1, "B")])
        try await store.refresh(a.id, details: nil, chapters: [info(3), info(2), info(1)], now: start + 60)
        try await store.refresh(b.id, details: nil, chapters: [info(2, "B"), info(1, "B")], now: start + 120)
        try await store.refresh(a.id, details: nil, chapters: [info(4), info(3), info(2), info(1)], now: start + 3 * 86400)
        let days = Feed.updates(try await store.database.read { try LibraryStore.updates($0) }, calendar: calendar)
        #expect(days.map { $0.items.map(\.manga.remoteID) } == [["a"], ["b", "a"]])
        #expect(days[1].items[1].items.map(\.chapter.number) == [3, 2])
        #expect(Set(days.flatMap(\.items).map(\.id)).count == 3)
    }

    @Test func duplicatesKeepTheReleaseInUse() async throws {
        let manga = try await add("m", [info(3, "B"), info(2, "B"), info(2, "A"), info(1, "B"), info(1, "A"), info(nil, title: "Extra")])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 3, isFinished: false, pageCount: 9, needsSync: false)
        let items = try await store.database.read { try LibraryStore.chapters($0, of: manga.id) }
        #expect(Feed.hidingDuplicates(items).map(\.chapter.remoteID) == ["3.0B", "2.0B", "1.0A", "-1.0AExtra"])
    }

    @Test func readingTimesAddUp() async throws {
        for (manga, seconds) in [("a", 60.0), ("a", 30), ("b", 5)] {
            try await store.addSession(mangaID: manga, chapterID: "c", startedAt: start, seconds: seconds, pages: 1)
        }
        #expect(try await store.database.read { try LibraryStore.readingTimes($0) } == ["a": 90, "b": 5])
    }

    @Test func removalsCanBeUndone() async throws {
        let manga = try await add("m", [info(1)])
        try await store.refresh(manga.id, details: nil, chapters: [info(2), info(1)], now: start + 60)
        try await store.saveCategories([LibraryCategory(id: "c", name: "C", position: 0)])
        try await store.setCategories(["c"], for: [manga.id])
        try await store.saveProgress(chapterID: "mangadex|1.0A", page: 2, isFinished: false, pageCount: 9, needsSync: false, now: start + 90)
        let before = try await store.manga(manga.id), chaptersBefore = try await chapters(manga.id)

        let removal = try await store.removeFromLibrary([manga.id, "missing"])
        #expect(removal.count == 1)
        #expect(try await store.manga(manga.id)?.inLibrary == false)
        #expect(try await store.database.read { try LibraryStore.memberships($0) }.isEmpty)
        try await store.undo(removal)
        #expect(try await store.manga(manga.id) == before)
        #expect(try await store.database.read { try LibraryStore.memberships($0) } == [manga.id: ["c"]])

        let history = try await store.removeFromHistory(manga.id)
        #expect(try await store.database.read { try LibraryStore.history($0) }.isEmpty)
        #expect(try await chapters(manga.id).last?.lastPage == 2)
        try await store.undo(history)
        #expect(try await store.manga(manga.id) == before)
        #expect(try await chapters(manga.id) == chaptersBefore)
    }

    @Test func deletedDefaultCategoryIsIgnored() async throws {
        let manga = try await store.remember(MangaSummary(id: "m", title: "M"), from: .mangaDex)
        try await store.setInLibrary(true, manga: [manga.id], categories: ["gone"])
        #expect(try await store.manga(manga.id)?.inLibrary == true)
    }

    @Test func migrationCarriesProgressAndCanBeUndone() async throws {
        let other = SourceID(rawValue: "other")
        let old = try await add("old", [info(4), info(3, pages: 10), info(2, "B"), info(2), info(1), info(nil, title: "Side Story")])
        let new = try await add("new", [info(4, "N"), info(3, "N", pages: 20), info(2, "N"), info(nil, "N", title: "side story")], source: other, inLibrary: false)
        try await store.saveCategories([LibraryCategory(id: "c", name: "C", position: 0)])
        try await store.setCategories(["c"], for: [old.id])
        try await store.setRead(true, chapters: ["mangadex|1.0A", "mangadex|2.0A", "mangadex|-1.0ASide Story"], needsSync: false)
        try await store.setBookmarked(true, chapters: ["mangadex|2.0B"])
        try await store.saveProgress(chapterID: "mangadex|3.0A", page: 5, isFinished: false, pageCount: 10, needsSync: false, now: start + 50)
        try await store.addSession(mangaID: old.id, chapterID: "x", startedAt: start, seconds: 60, pages: 4)
        var tracked = try #require(try await store.manga(old.id))
        tracked.trackerID = 7
        try await store.update(tracked)

        let (oldBefore, newBefore) = (try await chapters(old.id), try await chapters(new.id))
        let preview = Migration.preview(from: oldBefore, to: newBefore)
        #expect(preview == MigrationPreview(oldChapters: 5, newChapters: 4, read: 3, matchedRead: 2))

        let record = try await store.migrate(from: old.id, to: new.id, needsSync: true)
        let moved = try #require(try await store.manga(new.id))
        #expect(moved.inLibrary && moved.trackerID == 7 && moved.addedAt == start && moved.lastReadAt == start + 50)
        let after = try await chapters(new.id)
        #expect(after.map(\.isRead) == [false, false, true, true])
        #expect(after.map(\.lastPage) == [0, 10, 0, 0])
        #expect(after[2].isBookmarked && after[2].needsSync && !after[0].needsSync)
        #expect(try await store.manga(old.id)?.inLibrary == false)
        #expect(try await chapters(old.id).filter(\.isRead).count == 3)
        #expect(try await store.database.read { try LibraryStore.history($0) }.map(\.manga.id) == [new.id])
        #expect(try await store.database.read { try LibraryStore.memberships($0) } == [new.id: ["c"]])
        #expect(try await store.database.read { try LibraryStore.readingTimes($0) } == [new.id: 60])

        try await store.undo(record)
        #expect(try await store.manga(old.id) == tracked)
        #expect(try await store.manga(new.id)?.inLibrary == false)
        #expect(try await chapters(old.id) == oldBefore)
        #expect(try await chapters(new.id).map { [$0.isRead, $0.isBookmarked, $0.lastPage > 0] } == newBefore.map { [$0.isRead, $0.isBookmarked, $0.lastPage > 0] })
        #expect(try await store.database.read { try LibraryStore.memberships($0) } == [old.id: ["c"]])
        #expect(try await store.database.read { try LibraryStore.readingTimes($0) } == [old.id: 60])
        await #expect(throws: (any Error).self) { try await store.migrate(from: old.id, to: old.id, needsSync: false) }
    }

    @Test func estimatesFollowTheUsualGap() {
        func day(_ offset: Int) -> Date { calendar.startOfDay(for: start).addingTimeInterval(Double(offset) * 86400 + 3600) }
        func next(_ days: [Int], today: Int) -> ReleaseEstimate.Result? { ReleaseEstimate.next(after: days.map(day), calendar: calendar, now: day(today)) }
        #expect(next([0, 7, 14, 21, 28], today: 30) == .init(date: calendar.startOfDay(for: day(35)), interval: 7, isLate: false))
        // One skipped week doesn't change the pattern, and several chapters in a day count once.
        #expect(next([0, 0, 7, 21, 28, 35], today: 36)?.interval == 7)
        #expect(next([0, 7, 14, 21], today: 30) == .init(date: calendar.startOfDay(for: day(30)), interval: 7, isLate: true))
        #expect(next([0, 7, 14, 21], today: 60) == nil)
        #expect(next([0, 7, 14], today: 15) == nil)
        #expect(next([0, 1, 30, 33, 80, 82], today: 83) == nil)
    }

    @Test func calendarLeavesOutFinishedSeries() async throws {
        func weekly(_ group: String) -> [ChapterInfo] {
            (1...6).reversed().map { info(Double($0), group, date: start.addingTimeInterval(Double($0) * 7 * 86400)) }
        }
        let ongoing = try await add("a", weekly("A"))
        let done = try await add("b", weekly("B"))
        try await store.refresh(done.id, details: MangaDetails(summary: .init(id: "b", title: "B"), status: .completed), chapters: weekly("B"))
        let upcoming = try await store.database.read { try LibraryStore.upcoming($0, now: start.addingTimeInterval(43 * 86400)) }
        #expect(upcoming.map(\.id) == [ongoing.id] && upcoming.first?.interval == 7)
    }

    @Test func automaticBackupsRotate() {
        let names = (0..<7).map { BackupSchedule.fileName(start.addingTimeInterval(Double($0) * 86400)) }
        #expect(BackupSchedule.expired(names + ["Tsuzuki 2024-01-01.json", "notes.txt"]) == [names[1], names[0]])
        #expect(!names[0].contains(":") && !names[0].contains("/"))
        #expect(BackupSchedule.daily.isDue(last: nil) && !BackupSchedule.off.isDue(last: nil))
        #expect(!BackupSchedule.weekly.isDue(last: start, now: start + 86400 * 6) && BackupSchedule.daily.isDue(last: start, now: start + 86400))
    }
}
