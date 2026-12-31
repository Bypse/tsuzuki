import Foundation
import LibraryKit
import SourceKit
import Testing
@testable import Tsuzuki

/// Answers like a Suwayomi server with one source that has settings.
private struct FakeSuwayomi: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let query = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let source = #"{"id":"7","name":"A","displayName":"A","lang":"en","iconUrl":"","contentWarning":"SAFE","supportsLatest":true,"isConfigurable":true}"#
        let body = query.contains("sources") ? #"{"data":{"sources":{"nodes":[\#(source)]}}}"#
            : #"{"data":{"extensions":{"nodes":[]},"fetchExtensions":{"extensions":[]}}}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite(.serialized) struct AppTests {
    private func makeApp() throws -> AppModel {
        AppModel(store: try .inMemory(), preferences: Preferences(), images: ImagePipeline(folder: .temporaryDirectory.appending(path: UUID().uuidString)),
                 savesPreferences: false, transport: FakeSuwayomi())
    }

    @Test func serversFromVersionOneGainSourceSettings() async throws {
        let app = try makeApp()
        let old = SuwayomiSourceInfo(id: "7", name: "A", displayName: "A", lang: "en", iconUrl: "", contentWarning: "SAFE", supportsLatest: true)
        try await app.store.save(Server(id: "s", kind: .suwayomi, name: "Home", url: URL(string: "http://a.test")!, sources: [old]))
        let running = Task { await app.start() }
        defer { running.cancel() }
        for _ in 0..<100 where app.source(SourceID(rawValue: "suwayomi:s:7"))?.hasOptions != true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.source(SourceID(rawValue: "suwayomi:s:7"))?.hasOptions == true)
    }

    @Test func automaticBackupCanBeRestored() async throws {
        let app = try makeApp()
        #expect(try await AutomaticBackup.run(app) == false)
        let manga = try await app.store.remember(MangaSummary(id: "m", title: "Paper Foxes"), from: .mangaDex)
        await app.addToLibrary([manga.id])
        #expect(try await AutomaticBackup.run(app))
        let file = try #require(AutomaticBackup.files().first)
        defer { try? FileManager.default.removeItem(at: file.url) }
        let other = try makeApp()
        try await other.store.restore(try Backup.decode(Data(contentsOf: file.url)))
        #expect(try await other.store.manga(manga.id)?.inLibrary == true)
        #expect(!BackupSchedule.daily.isDue(last: file.date))
    }

    @Test func updateChecksFollowTheSettings() async throws {
        let app = try makeApp()
        for (id, status) in [("a", PublicationStatus.ongoing), ("b", .completed)] {
            let summary = MangaSummary(id: id, title: id)
            let manga = try await app.store.remember(summary, from: .mangaDex)
            await app.addToLibrary([manga.id])
            let chapter = ChapterInfo(id: "c\(id)", mangaID: id, title: "", number: 1)
            try await app.store.refresh(manga.id, details: MangaDetails(summary: summary, status: status), chapters: [chapter])
        }
        let shelf = try await app.store.read { try LibraryStore.library($0) }
        func titles(_ change: (inout Preferences) -> Void, _ categories: [String: Set<String>] = [:]) -> [String] {
            var preferences = Preferences()
            change(&preferences)
            return LibraryUpdater.included(shelf, memberships: categories, preferences: preferences).map(\.title).sorted()
        }
        #expect(titles { _ in } == ["a", "b"])
        #expect(titles { $0.skipsFinished = true } == ["a"])
        #expect(titles { $0.skipsUnstarted = true }.isEmpty)
        let id = shelf.first { $0.manga.title == "a" }!.id
        #expect(titles({ $0.excludedCategories = ["x"] }, [id: ["x"]]) == ["b"])
        #expect(titles({ $0.excludedCategories = ["x"] }, [id: ["x", "y"]]) == ["a", "b"])
    }

    @Test func removingCanBeUndone() async throws {
        let app = try makeApp()
        let manga = try await app.store.remember(MangaSummary(id: "m", title: "M"), from: .mangaDex)
        await app.addToLibrary([manga.id])
        await app.removeFromLibrary([manga.id])
        #expect(try await app.store.manga(manga.id)?.inLibrary == false)
        try await app.notice?.undo?()
        #expect(try await app.store.manga(manga.id)?.inLibrary == true)
    }
}
