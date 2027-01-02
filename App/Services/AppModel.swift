import Foundation
import LibraryKit
import Observation
import SourceKit
import SwiftUI

/// Shared state and services for the whole app.
@MainActor @Observable
final class AppModel {
    let store: LibraryStore
    let images: ImagePipeline
    let lock = AppLock()
    @ObservationIgnored private(set) lazy var downloads = Downloader(app: self)
    @ObservationIgnored private(set) lazy var updater = LibraryUpdater(app: self)
    @ObservationIgnored private(set) lazy var tracker = AniList(app: self)
    @ObservationIgnored private(set) lazy var extensions = ExtensionManager(app: self)

    var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            if savesPreferences { preferences.save() }
            if preferences.mangaDex != oldValue.mangaDex { rebuildSources() }
        }
    }

    private(set) var servers: [Server] = []
    private(set) var sources: [any MangaSource] = []
    @ObservationIgnored private var sourcesByID: [SourceID: any MangaSource] = [:]
    @ObservationIgnored private var suwayomi: [String: SuwayomiServer] = [:]
    @ObservationIgnored private let savesPreferences: Bool
    @ObservationIgnored private let extraSources: [any MangaSource]
    @ObservationIgnored private var isSyncing = false
    /// Stands in for the network in tests.
    @ObservationIgnored private let transport: (any HTTPTransport)?

    /// Where comics added by hand are kept.
    @ObservationIgnored let filesFolder: URL
    /// Goes up whenever those files change, so lists of them load again.
    private(set) var fileChanges = 0

    /// A short message shown over the current screen.
    var notice: Notice?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let symbol: String
        /// Takes back what the message describes.
        var undo: (@MainActor () async throws -> Void)?

        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    init(store: LibraryStore, preferences: Preferences = .load(), images: ImagePipeline = ImagePipeline(),
         savesPreferences: Bool = true, extraSources: [any MangaSource] = [], transport: (any HTTPTransport)? = nil,
         filesFolder: URL = LocalSource.defaultFolder) {
        self.store = store
        self.preferences = preferences
        self.images = images
        self.savesPreferences = savesPreferences
        self.extraSources = extraSources
        self.transport = transport
        self.filesFolder = filesFolder
        rebuildSources()
    }

    /// Opens the saved library. If it can't be opened it is set aside, never deleted.
    static func live() -> AppModel {
        let file = URL.applicationSupportDirectory.appending(path: "Library/library.sqlite")
        do {
            return AppModel(store: try .onDisk(at: file))
        } catch {
            let folder = file.deletingLastPathComponent()
            let aside = URL.applicationSupportDirectory.appending(path: "Library damaged \(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: folder, to: aside)
            guard let store = (try? LibraryStore.onDisk(at: file)) ?? (try? LibraryStore.inMemory()) else {
                fatalError("No database could be opened: \(error)")
            }
            let app = AppModel(store: store)
            app.notice = Notice(text: "Your library couldn't be opened, so Tsuzuki started a new one. The old file was kept.",
                                symbol: "exclamationmark.triangle.fill")
            return app
        }
    }

    func start() async {
        await images.trim()
        // Made right away, so it's easy to find in the Files app.
        try? FileManager.default.createDirectory(at: filesFolder, withIntermediateDirectories: true)
        await cleanPictures()
        try? await store.requeueInterruptedDownloads()
        downloads.resume()
        Task { await opened() }
        await syncProgress()
        do {
            for try await servers in store.observe(LibraryStore.servers) where servers != self.servers {
                self.servers = servers
                rebuildSources()
                Task { await extensions.loadAll() }
            }
        } catch { show(error) }
    }

    /// Upkeep to do whenever the app comes to the front.
    func opened() async {
        await AutomaticBackup.runIfDue(self)
        await updater.runIfDue()
    }

    func show(_ text: String, symbol: String = "checkmark.circle.fill", undo: (@MainActor () async throws -> Void)? = nil) {
        notice = Notice(text: text, symbol: symbol, undo: undo)
    }

    func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        if preferences.haptics { UIImpactFeedbackGenerator(style: style).impactOccurred() }
    }

    func show(_ error: any Error) {
        guard !error.isCancellation else { return }
        notice = Notice(text: error.explanation, symbol: "exclamationmark.triangle.fill")
    }

    // MARK: Sources

    func source(_ id: SourceID) -> (any MangaSource)? { sourcesByID[id] }

    func sourceName(_ id: SourceID) -> String { source(id)?.name ?? "Unavailable source" }

    func suwayomiServer(_ server: Server) -> SuwayomiServer? { suwayomi[server.id] }

    static func login(for serverID: String) -> ServerLogin { Keychain.get(ServerLogin.self, for: "server.\(serverID)") ?? .none }

    private func rebuildSources() {
        var result: [any MangaSource] = extraSources + [MangaDexSource(options: preferences.mangaDex), LocalSource(root: filesFolder)]
        suwayomi = [:]
        for server in servers {
            let login = Self.login(for: server.id)
            switch server.kind {
            case .mangaDex, .files: break
            case .komga:
                result.append(KomgaSource(id: SourceID(rawValue: "komga:\(server.id)"), name: server.name, base: server.url, login: login))
            case .kavita:
                guard case .apiKey(let key) = login else { continue }
                result.append(KavitaSource(id: SourceID(rawValue: "kavita:\(server.id)"), name: server.name, base: server.url, apiKey: key))
            case .suwayomi:
                let client = SuwayomiServer(base: server.url, login: login, transport: transport ?? URLSessionTransport())
                suwayomi[server.id] = client
                result += server.sources.map {
                    SuwayomiSource(id: SourceID(rawValue: "suwayomi:\(server.id):\($0.id)"), info: $0, server: client)
                }
            }
        }
        sources = result
        sourcesByID = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Tests the connection, then saves the server and its sign-in.
    func addServer(kind: SourceKind, name: String, url: URL, login: ServerLogin, replacing old: Server? = nil) async throws {
        var server = Server(id: old?.id ?? UUID().uuidString, kind: kind, name: name, url: url, position: old?.position ?? servers.count)
        let id = SourceID(rawValue: "check")
        switch kind {
        case .mangaDex, .files: return
        case .komga: try await KomgaSource(id: id, name: name, base: url, login: login).check()
        case .kavita:
            guard case .apiKey(let key) = login else { throw SourceError.notSignedIn }
            try await KavitaSource(id: id, name: name, base: url, apiKey: key).check()
        case .suwayomi: server.sources = try await SuwayomiServer(base: url, login: login).sources()
        }
        guard Keychain.set(login, for: "server.\(server.id)") else {
            throw SourceError.service("The sign-in couldn't be saved to the Keychain.")
        }
        try await store.save(server)
        if let index = servers.firstIndex(where: { $0.id == server.id }) { servers[index] = server } else { servers.append(server) }
        rebuildSources()
    }

    func removeServer(_ server: Server) async {
        do {
            try await store.deleteServer(server.id)
            Keychain.remove("server.\(server.id)")
            servers.removeAll { $0.id == server.id }
            rebuildSources()
        } catch { show(error) }
    }

    /// Picks up extensions that were installed or removed on a Suwayomi server.
    func reloadSources(of server: Server) async throws {
        guard let client = suwayomi[server.id] else { return }
        var updated = server
        updated.sources = try await client.sources()
        // Compared without order, so a server that lists them differently each time doesn't cause endless saving.
        guard Set(updated.sources) != Set(server.sources) else { return }
        try await store.save(updated)
    }

    // MARK: Library

    func addToLibrary(_ ids: [String]) async {
        do {
            try await store.setInLibrary(true, manga: ids, categories: preferences.defaultCategory.map { [$0] } ?? [])
            haptic()
        } catch { show(error) }
    }

    func removeFromLibrary(_ ids: [String]) async {
        do {
            let removal = try await store.removeFromLibrary(ids)
            guard removal.count > 0 else { return }
            show(removal.count == 1 ? "Removed from library." : "Removed \(removal.count) manga from library.", symbol: "bookmark.slash.fill") { [store] in
                try await store.undo(removal)
            }
        } catch { show(error) }
    }

    func removeFromHistory(_ manga: Manga) async {
        do {
            let removal = try await store.removeFromHistory(manga.id)
            show("Removed from history.", symbol: "trash.fill") { [store] in try await store.undo(removal) }
        } catch { show(error) }
    }

    // MARK: Files and pictures

    /// Asks where new files belong. Files already in the Manga folder only need to be added to the library.
    func offerImport(_ urls: [URL], to series: String? = nil) {
        let files = urls.filter(\.isFileURL), inside = filesFolder.standardizedFileURL.path + "/"
        guard !files.isEmpty else { return }
        let known = Set(files.compactMap { url -> String? in
            let path = url.standardizedFileURL.path
            return path.hasPrefix(inside) ? path.dropFirst(inside.count).split(separator: "/").first.map(String.init) : nil
        })
        guard !known.isEmpty else {
            Task { await ImportSheet.present(files, series: series, app: self) }
            return
        }
        Task {
            do {
                for id in known { try await addSeries(id) }
                show(known.count == 1 ? "\(LocalSource.title(known.first ?? "")) is in your library." : "\(known.count) series are in your library.")
            } catch { show(error) }
        }
    }

    private func addSeries(_ id: String) async throws {
        let manga = try await store.remember(LocalSource(root: filesFolder).summary(id), from: .files)
        try await refresh(manga)
        if !manga.inLibrary { await addToLibrary([manga.id]) }
        fileChanges += 1
    }

    /// Copies comics into the app and adds the series to the library.
    func addFiles(_ urls: [URL], to series: String) async throws -> FileImport.Result {
        let result = await FileImport.add(urls, to: series, root: filesFolder)
        guard result.added + result.known > 0 else {
            throw SourceError.service(result.problems.isEmpty ? "Nothing was added." : result.problems.prefix(5).joined(separator: "\n"))
        }
        try await addSeries(result.mangaID)
        return result
    }

    /// Deletes a series that was added from files. This can't be undone.
    func deleteFiles(of manga: Manga) async throws {
        guard manga.source == .files else { return }
        let url = try LocalSource(root: filesFolder).file(manga.remoteID)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try await store.delete(manga: manga.id)
        fileChanges += 1
    }

    func setCover(_ data: Data, around y: Double, for manga: Manga) async throws {
        let name = "\(UUID().uuidString).jpg"
        try await Task.detached { try SavedPictures.write(PageExport.cover(data, around: y), to: SavedPictures.covers.appending(path: name)) }.value
        guard let url = URL(string: "\(Manga.customCoverScheme)://custom/\(name)") else { return }
        try await store.setCover(ImageRef(url: url), for: manga.id)
    }

    func removePageBookmarks(_ marks: [PageBookmark]) async {
        do {
            try await store.removePageBookmarks(marks.map(\.id))
            show(marks.count == 1 ? "Removed the bookmark." : "Removed \(marks.count) bookmarks.", symbol: "bookmark.slash.fill") { [store] in try await store.add(marks) }
        } catch { show(error) }
    }

    private func cleanPictures() async {
        guard !DemoFlag.isOn, let used = try? await store.read({ db in
            (try LibraryStore.bookmarkedPages(db).map { "\($0.id).jpg" }, try LibraryStore.customCovers(db), try LibraryStore.isEmpty(db))
        }), !used.2 else { return } // A library that had to be started over must not take the pictures with it.
        await Task.detached(priority: .utility) { SavedPictures.clean(previews: Set(used.0), covers: Set(used.1)) }.value
    }

    func readerDefaults(for manga: Manga) -> ReaderSettings {
        manga.suggestedDirection == .webtoon ? preferences.webtoonReader : preferences.reader
    }

    /// The chapter to continue with, or nil when there's nothing left to read.
    func resumeRequest(_ manga: Manga) async -> ReaderRequest? {
        let id = manga.id
        guard let chapters = try? await store.read({ try LibraryStore.chapters($0, of: id) }).map(\.chapter),
              let next = LibraryStore.resumeChapter(in: chapters) else { return nil }
        return ReaderRequest(manga: manga, chapterID: next.id)
    }

    // MARK: Reading

    func refresh(_ manga: Manga) async throws {
        guard let source = source(manga.source) else { throw SourceError.service("The source for this manga is no longer set up.") }
        async let details = source.details(mangaID: manga.remoteID)
        async let chapters = source.chapters(mangaID: manga.remoteID)
        try await store.refresh(manga.id, details: details, chapters: chapters)
    }

    func pages(of chapter: Chapter, in manga: Manga) async throws -> [ImageRef] {
        if let saved = downloads.savedPages(chapter) { return saved }
        guard let source = source(manga.source) else { throw SourceError.service("The source for this manga is no longer set up.") }
        return try await source.pages(chapterID: chapter.remoteID)
    }

    func saveProgress(_ chapter: Chapter, in manga: Manga, page: Int, isFinished: Bool, pageCount: Int) async {
        guard !preferences.incognito else { return }
        do {
            try await store.saveProgress(chapterID: chapter.id, page: page, isFinished: isFinished, pageCount: pageCount,
                                         needsSync: source(manga.source)?.syncsProgress ?? false)
        } catch { show(error) }
    }

    /// Called when someone leaves a chapter.
    func finishedReading(_ chapter: Chapter, in manga: Manga, isFinished: Bool) async {
        guard !preferences.incognito else { return }
        await syncProgress()
        guard isFinished else { return }
        if let number = chapter.number { await tracker.report(manga, chapter: number) }
        if preferences.deletesAfterReading { await downloads.remove([chapter]) }
    }

    func setRead(_ isRead: Bool, _ chapters: [Chapter], in manga: Manga) async {
        do {
            try await store.setRead(isRead, chapters: chapters.map(\.id), needsSync: source(manga.source)?.syncsProgress ?? false)
            await syncProgress()
        } catch { show(error) }
    }

    /// Sends progress that servers haven't received yet. Failures stay queued for next time.
    func syncProgress() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        guard let pending = try? await store.chaptersNeedingSync() else { return }
        for (mangaID, chapters) in Dictionary(grouping: pending, by: \.mangaID) {
            guard let manga = try? await store.manga(mangaID), let source = source(manga.source) else { continue }
            do {
                let started = chapters.filter(\.isStarted)
                for chapter in started {
                    try await source.setProgress(ReadProgress(page: chapter.lastPage, isCompleted: false), chapterID: chapter.remoteID, mangaID: manga.remoteID)
                    try await store.markSynced(chapter)
                }
                for isRead in [true, false] {
                    let group = chapters.filter { !$0.isStarted && $0.isRead == isRead }
                    guard !group.isEmpty else { continue }
                    try await source.setRead(isRead, chapterIDs: group.map(\.remoteID), mangaID: manga.remoteID)
                    for chapter in group { try await store.markSynced(chapter) }
                }
            } catch { continue }
        }
    }
}

extension Error {
    var isCancellation: Bool { self is CancellationError || (self as? URLError)?.code == .cancelled }

    /// Plain wording for problems people can act on.
    var explanation: String {
        guard let error = self as? URLError else { return localizedDescription }
        return switch error.code {
        case .notConnectedToInternet, .dataNotAllowed: "You're offline. Downloaded chapters still work."
        case .timedOut: "The server took too long to answer."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: "Tsuzuki couldn't reach the server. Check that it's on and the address is right."
        case .networkConnectionLost: "The connection dropped. Try again."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
            "The server's security certificate isn't trusted."
        default: error.localizedDescription
        }
    }
}
