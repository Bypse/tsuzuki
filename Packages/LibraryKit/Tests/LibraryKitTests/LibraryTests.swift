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
        try await store.clearHistory(manga: [manga.id])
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
