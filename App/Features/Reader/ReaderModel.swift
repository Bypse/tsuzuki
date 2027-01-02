import LibraryKit
import Observation
import SourceKit
import SwiftUI

struct ReaderRequest: Identifiable, Hashable {
    var id: String { chapterID }
    let manga: Manga
    let chapterID: String
    /// Opens this page instead of the saved place.
    var page: Int?
}

/// One stop in the reader: some pages of a chapter, or the card between two chapters.
enum ReaderItem: Hashable, Sendable {
    case pages(chapterID: String, [Int])
    /// The card shown after the named chapter.
    case boundary(after: String)
}

@MainActor @Observable
final class ReaderModel {
    struct Segment { let chapter: Chapter; let pages: [ImageRef] }

    let app: AppModel
    private(set) var manga: Manga
    private(set) var chapters: [Chapter] = []
    private(set) var segments: [Segment] = []
    private(set) var problem: (any Error)?
    /// Chapters whose loading failed, shown on the card between chapters.
    private(set) var failures: [String: String] = [:]

    private(set) var currentChapterID: String
    private(set) var currentPage = 0
    /// Where the views should move. Changes when someone uses the slider or the chapter buttons.
    private(set) var target: Target?

    /// Where someone was before jumping far away.
    private(set) var returnPoint: ReturnPoint?
    struct ReturnPoint: Equatable { let chapterID: String; let page: Int; let wasFinished: Bool }
    /// Page turns since the jump. After a few, the new place is clearly the right one.
    @ObservationIgnored private var turnsSinceJump = 0
    @ObservationIgnored private var finishedHere: Set<String> = []

    private(set) var pageBookmarks: [PageBookmark] = []
    /// A page being held, or chosen from the menu, to do something with it.
    var chosenPage: ChosenPage?
    struct ChosenPage: Identifiable { let id = UUID(); let chapterID: String; let page: Int; var y = 0.5 }

    struct Target: Equatable { let id = UUID(); let chapterID: String; let page: Int }

    /// Wide pages found so far, by chapter.
    private(set) var widePages: [String: Set<Int>] = [:]
    var usesSpreads = false
    /// Webtoons can scroll by themselves.
    var isAutoScrolling = false

    var settings: ReaderSettings { didSet { if settings != oldValue { saveSettings() } } }
    private(set) var hasOwnSettings: Bool

    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var session = Session()
    private let startPage: Int?

    private struct Session {
        var chapterID: String?
        var startedAt = Date()
        var seconds = 0.0
        var pages: Set<Int> = []
        var lastEvent = Date()
        var finished = false
    }

    init(request: ReaderRequest, app: AppModel) {
        self.app = app
        manga = request.manga
        currentChapterID = request.chapterID
        startPage = request.page
        let own = request.manga.readerSettings.flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) }
        hasOwnSettings = own != nil
        settings = own ?? app.readerDefaults(for: request.manga)
    }

    var direction: ReadingDirection { settings.direction ?? manga.suggestedDirection ?? .rightToLeft }
    var current: Segment? { segments.first { $0.chapter.id == currentChapterID } }
    var pageCount: Int { current?.pages.count ?? 0 }
    var style: ImageStyle { ImageStyle(maxWidth: maxWidth, cropsBorders: settings.cropBorders && direction != .webtoon, tone: settings.tone) }
    @ObservationIgnored var maxWidth = 1400

    func chapter(_ id: String) -> Chapter? { chapters.first { $0.id == id } }
    func segment(_ id: String) -> Segment? { segments.first { $0.chapter.id == id } }

    func neighbor(of id: String, forward: Bool) -> Chapter? {
        guard let chapter = chapter(id) else { return nil }
        // Chapters already open here stay reachable, even once they count as read.
        let skipsRead = app.preferences.skipsReadChapters
        let infos = chapters.filter { !skipsRead || !$0.isRead || $0.id == id || segment($0.id) != nil }.map(\.info)
        let next = forward ? ChapterOrder.next(after: chapter.info, in: infos) : ChapterOrder.previous(before: chapter.info, in: infos)
        return next.flatMap { self.chapter($0.id) }
    }

    // MARK: Loading

    func start() async {
        do {
            let id = manga.id
            chapters = try await app.store.read { try LibraryStore.chapters($0, of: id).map(\.chapter) }
            if let latest = try await app.store.manga(id) { manga = latest }
            pageBookmarks = try await app.store.read { try LibraryStore.bookmarkedPages($0, of: id) }.map(\.bookmark)
            guard let first = chapter(currentChapterID) else { throw SourceError.notFound }
            await open(first, page: startPage ?? (first.isRead ? 0 : first.lastPage))
        } catch { problem = error }
    }

    /// Replaces what's on screen with a chapter.
    func open(_ chapter: Chapter, page: Int = 0) async {
        endSession()
        problem = nil
        segments = []
        currentChapterID = chapter.id
        currentPage = 0
        do {
            let pages = try await app.pages(of: chapter, in: manga)
            guard currentChapterID == chapter.id else { return }
            guard !pages.isEmpty else { throw SourceError.notFound }
            segments = [Segment(chapter: chapter, pages: pages)]
            jump(to: page)
            show(chapterID: chapter.id, pages: [currentPage])
        } catch { if !error.isCancellation, currentChapterID == chapter.id { problem = error } }
    }

    /// Loads the chapter beside a loaded one, so reading can continue into it.
    func extend(from id: String, forward: Bool) {
        guard let next = neighbor(of: id, forward: forward), segment(next.id) == nil, loading.insert(next.id).inserted else { return }
        failures[next.id] = nil
        Task {
            defer { loading.remove(next.id) }
            do {
                let pages = try await app.pages(of: next, in: manga)
                guard !pages.isEmpty else { throw SourceError.notFound }
                guard let index = segments.firstIndex(where: { $0.chapter.id == id }), segment(next.id) == nil else { return }
                segments.insert(Segment(chapter: next, pages: pages), at: forward ? index + 1 : index)
            } catch { if !error.isCancellation { failures[next.id] = error.explanation } }
        }
    }

    func image(_ ref: ImageRef) async throws -> UIImage {
        try await app.images.image(ref, style: style, from: app.source(manga.source))
    }

    private func preload(after page: Int, in segment: Segment) {
        let (images, style, source) = (app.images, style, app.source(manga.source))
        for ref in segment.pages.dropFirst(page + 1).prefix(app.preferences.preloadedPages) {
            Task(priority: .utility) { _ = try? await images.image(ref, style: style, from: source) }
        }
    }

    /// Keeps the next few chapters saved, for manga in the library.
    private func downloadAhead(of id: String) {
        let count = app.preferences.downloadsAhead
        guard count > 0, manga.inLibrary, let current = chapter(id) else { return }
        let infos = chapters.map(\.info)
        var next: [Chapter] = []
        var last = current.info
        while next.count < count, let info = ChapterOrder.next(after: last, in: infos), let chapter = chapter(info.id) {
            next.append(chapter)
            last = info
        }
        let waiting = next.filter { !$0.isRead && app.downloads.savedPages($0) == nil }
        guard !waiting.isEmpty else { return }
        Task { await app.downloads.addQuietly(waiting) }
    }

    // MARK: Position

    func jump(to page: Int) {
        guard let current else { return }
        currentPage = min(max(0, page), current.pages.count - 1)
        target = Target(chapterID: currentChapterID, page: currentPage)
    }

    // MARK: Jumping back

    private func rememberPlace() {
        // Several jumps in a row still lead back to where reading stopped.
        guard returnPoint == nil, segment(currentChapterID) != nil else { return }
        turnsSinceJump = 0
        returnPoint = ReturnPoint(chapterID: currentChapterID, page: currentPage,
                                  wasFinished: finishedHere.contains(currentChapterID) || chapter(currentChapterID)?.isRead == true)
    }

    /// Moves with the slider.
    func slide(to page: Int) {
        if abs(page - currentPage) >= 3 { rememberPlace() }
        jump(to: page)
        clearReturnPointIfThere()
    }

    /// Opens another chapter from the buttons or the list.
    func skip(to chapter: Chapter) async {
        rememberPlace()
        await open(chapter)
    }

    func jumpBack() async {
        guard let point = returnPoint else { return }
        returnPoint = nil
        // Passing the last page by accident must not leave the chapter marked as read.
        if !point.wasFinished, finishedHere.remove(point.chapterID) != nil, !app.preferences.incognito, let chapter = chapter(point.chapterID) {
            if session.chapterID == point.chapterID { session.finished = false }
            await saveTask?.value
            let releases = chapters.filter { $0.id == chapter.id || ($0.number != nil && $0.number == chapter.number && !$0.isRead) }
            await app.setRead(false, releases, in: manga)
        }
        if point.chapterID == currentChapterID { jump(to: point.page) } else if let chapter = chapter(point.chapterID) { await open(chapter, page: point.page) }
    }

    private func clearReturnPointIfThere() {
        if let point = returnPoint, point.chapterID == currentChapterID, point.page == currentPage { returnPoint = nil }
    }

    // MARK: Pages

    func isBookmarked(_ page: Int, in chapterID: String) -> Bool { pageBookmarks.contains { $0.chapterID == chapterID && $0.page == page } }

    func toggleBookmark(_ page: Int, in chapterID: String) {
        app.haptic()
        let (store, mangaID) = (app.store, manga.id)
        if let mark = pageBookmarks.first(where: { $0.chapterID == chapterID && $0.page == page }) {
            pageBookmarks.removeAll { $0.id == mark.id }
            Task { try? await store.removePageBookmarks([mark.id]) }
            return
        }
        guard let ref = pageImage(page, in: chapterID) else { return }
        let mark = PageBookmark(mangaID: mangaID, chapterID: chapterID, page: page)
        pageBookmarks.append(mark)
        let (images, source) = (app.images, app.source(manga.source))
        Task {
            try? await store.add([mark])
            // A small copy, so the list of bookmarks also works offline.
            guard let data = try? await images.data(ref, from: source) else { return }
            await Task.detached(priority: .utility) { if let preview = try? PageExport.preview(data) { try? SavedPictures.write(preview, to: SavedPictures.preview(mark.id)) } }.value
        }
    }

    func pageImage(_ page: Int, in chapterID: String) -> ImageRef? {
        guard let pages = segment(chapterID)?.pages, pages.indices.contains(page) else { return nil }
        return pages[page]
    }

    func noteWide(_ page: Int, in chapterID: String) { widePages[chapterID, default: []].insert(page) }

    func groups(for id: String) -> [[Int]] {
        guard let segment = segment(id) else { return [] }
        guard usesSpreads else { return segment.pages.indices.map { [$0] } }
        return SpreadLayout.groups(count: segment.pages.count, wide: widePages[id] ?? [], offset: settings.offsetSpreads)
    }

    func item(for page: Int, in id: String) -> ReaderItem? {
        groups(for: id).first { $0.contains(page) }.map { .pages(chapterID: id, $0) }
    }

    func item(after item: ReaderItem) -> ReaderItem? {
        switch item {
        case .pages(let id, let pages):
            guard let last = pages.last else { return nil }
            return self.item(for: last + 1, in: id) ?? .boundary(after: id)
        case .boundary(let id):
            guard let next = neighbor(of: id, forward: true) else { return nil }
            return self.item(for: 0, in: next.id)
        }
    }

    func item(before item: ReaderItem) -> ReaderItem? {
        switch item {
        case .pages(let id, let pages):
            guard let first = pages.first else { return nil }
            if first > 0 { return self.item(for: first - 1, in: id) }
            return neighbor(of: id, forward: false).map { .boundary(after: $0.id) }
        case .boundary(let id):
            guard let segment = segment(id) else { return nil }
            return self.item(for: segment.pages.count - 1, in: id)
        }
    }

    /// Called by the views whenever the visible pages change.
    func show(_ item: ReaderItem) {
        switch item {
        case .pages(let id, let pages): show(chapterID: id, pages: pages)
        case .boundary(let id):
            if segment(id) != nil { extend(from: id, forward: true) } else if let next = neighbor(of: id, forward: true) {
                extend(from: next.id, forward: false)
            }
        }
    }

    func show(chapterID: String, pages: [Int], reachedEnd: Bool = false) {
        guard let segment = segment(chapterID), let first = pages.first, let last = pages.last else { return }
        if chapterID != session.chapterID {
            endSession()
            session = Session(chapterID: chapterID)
            downloadAhead(of: chapterID)
        }
        if returnPoint != nil, (chapterID, first) != (currentChapterID, currentPage) { turnsSinceJump += 1 }
        currentChapterID = chapterID
        currentPage = first
        clearReturnPointIfThere()
        if turnsSinceJump >= 6 { returnPoint = nil }
        // A long pause isn't reading time.
        session.seconds += min(Date().timeIntervalSince(session.lastEvent), 180)
        session.lastEvent = Date()
        session.pages.formUnion(pages)
        let isFinished = last >= segment.pages.count - 1 && (direction != .webtoon || reachedEnd)
        session.finished = session.finished || isFinished
        if isFinished { finishedHere.insert(chapterID) }
        if last >= segment.pages.count - 4 { extend(from: chapterID, forward: true) }
        preload(after: last, in: segment)
        saveTask?.cancel()
        let (chapter, manga, count, finished) = (segment.chapter, manga, segment.pages.count, session.finished)
        saveTask = Task {
            if !finished { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await app.saveProgress(chapter, in: manga, page: first, isFinished: finished, pageCount: count)
        }
    }

    /// Records time spent and lets servers know. Safe to call more than once.
    func endSession() {
        guard let id = session.chapterID, let segment = segment(id) else { return }
        let done = session
        session = Session()
        saveTask?.cancel()
        let seconds = done.seconds + min(Date().timeIntervalSince(done.lastEvent), 180)
        let (manga, app, page) = (manga, app, currentChapterID == id ? currentPage : done.pages.max() ?? 0)
        Task {
            await app.saveProgress(segment.chapter, in: manga, page: page, isFinished: done.finished, pageCount: segment.pages.count)
            if !app.preferences.incognito {
                try? await app.store.addSession(mangaID: manga.id, chapterID: id, startedAt: done.startedAt, seconds: seconds, pages: done.pages.count)
            }
            await app.finishedReading(segment.chapter, in: manga, isFinished: done.finished)
        }
    }

    /// Restarts the clock after the app was in the background.
    func resumeSession() {
        guard session.chapterID == nil, segment(currentChapterID) != nil else { return }
        show(chapterID: currentChapterID, pages: [currentPage])
    }

    // MARK: Settings

    func setOwnSettings(_ own: Bool) {
        hasOwnSettings = own
        if !own { settings = app.readerDefaults(for: manga) }
        saveSettings()
    }

    private func saveSettings() {
        if !hasOwnSettings {
            if manga.suggestedDirection == .webtoon { app.preferences.webtoonReader = settings } else { app.preferences.reader = settings }
        }
        let (store, id, data) = (app.store, manga.id, hasOwnSettings ? try? JSONEncoder().encode(settings) : nil)
        Task {
            guard var manga = try? await store.manga(id), manga.readerSettings != data else { return }
            manga.readerSettings = data
            try? await store.update(manga)
        }
    }

    func toggleBookmark() {
        guard let index = chapters.firstIndex(where: { $0.id == currentChapterID }) else { return }
        chapters[index].isBookmarked.toggle()
        app.haptic()
        let (store, chapter) = (app.store, chapters[index])
        Task { try? await store.setBookmarked(chapter.isBookmarked, chapters: [chapter.id]) }
    }
}
