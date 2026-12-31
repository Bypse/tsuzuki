import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SourceKit

private let env = ProcessInfo.processInfo.environment
private func url(_ port: Int) -> URL { URL(string: "http://localhost:\(port)")! }

/// Prints each request (never its query or headers), so a hang or failure shows where it happened.
private struct LoggingTransport: HTTPTransport {
    private let inner = URLSessionTransport()
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        print("→", request.httpMethod ?? "", request.url?.path() ?? "")
        let reply = try await inner.send(request)
        print("←", reply.1.statusCode)
        // Nothing private here: the server and its login are made up for this run.
        if let body = request.httpBody, String(decoding: body, as: UTF8.self).contains("updateSourcePreference") {
            print("  ", String(decoding: reply.0.prefix(700), as: UTF8.self))
        }
        return reply
    }
}

/// Runs against real servers started by scripts/start-servers.sh.
@Suite(.enabled(if: env["TEST_PASSWORD"] != nil), .serialized)
struct LiveServerTests {
    private var login: ServerLogin { .password(user: env["TEST_USER"]!, password: env["TEST_PASSWORD"]!) }

    /// The path every source must support: browse, search, open, read, sync.
    private func exercise(_ source: any MangaSource) async throws {
        let shelf = try await source.browse(.popular, page: 0)
        #expect(Set(shelf.items.map(\.title)) == ["Harbor Lights", "Paper Foxes"])
        #expect(try await source.browse(.latest, page: 0).items.count == 2)
        let hits = try await source.search("Paper", filters: [], page: 0)
        #expect(hits.items.map(\.title) == ["Paper Foxes"])
        let manga = try #require(hits.items.first)
        #expect(try await source.details(mangaID: manga.id).summary.title == "Paper Foxes")
        #expect(try await !source.imageData(#require(manga.cover)).isEmpty)

        let filters = try await source.filters()
        #expect(try await source.search("", filters: filters, page: 0).items.count == 2)

        let chapters = try await source.chapters(mangaID: manga.id)
        #expect(chapters.map(\.number) == [2, 1])
        let first = try #require(chapters.last)
        #expect(first.progress == nil)
        let pages = try await source.pages(chapterID: first.id)
        #expect(pages.count == 3)
        for page in pages { #expect(try await source.imageData(page).starts(with: [0x89, 0x50, 0x4E, 0x47])) }

        func progress() async throws -> ReadProgress? {
            try await source.chapters(mangaID: manga.id).first { $0.id == first.id }?.progress
        }
        try await source.setProgress(.init(page: 1, isCompleted: false), chapterID: first.id, mangaID: manga.id)
        #expect(try await progress() == .init(page: 1, isCompleted: false))
        try await source.setProgress(.init(page: 2, isCompleted: true), chapterID: first.id, mangaID: manga.id)
        #expect(try await progress()?.isCompleted == true)
        try await source.setRead(false, chapterIDs: [first.id], mangaID: manga.id)
        #expect(try await progress()?.isCompleted != true)
        try await source.setRead(true, chapterIDs: chapters.map(\.id), mangaID: manga.id)
        #expect(try await source.chapters(mangaID: manga.id).allSatisfy { $0.progress?.isCompleted == true })
        try await source.setRead(false, chapterIDs: chapters.map(\.id), mangaID: manga.id)
        #expect(try await source.chapters(mangaID: manga.id).allSatisfy { $0.progress?.isCompleted != true })
    }

    @Test func komga() async throws {
        for login in [ServerLogin.apiKey(env["KOMGA_KEY"]!), .password(user: env["TEST_EMAIL"]!, password: env["TEST_PASSWORD"]!)] {
            let source = KomgaSource(id: .init(rawValue: "k"), name: "Komga", base: url(25600), login: login, transport: LoggingTransport())
            try await source.check()
            try await exercise(source)
        }
        // Linux's URLSession hangs on this reply. Tests/NetworkTests.swift covers it with Apple's.
        #if canImport(Darwin)
        let wrong = KomgaSource(id: .init(rawValue: "k"), name: "Komga", base: url(25600), login: .apiKey("wrong"), transport: LoggingTransport())
        await #expect(throws: SourceError.notSignedIn) { try await wrong.check() }
        #endif
    }

    @Test func komgaFilters() async throws {
        let source = KomgaSource(id: .init(rawValue: "k"), name: "Komga", base: url(25600), login: .apiKey(env["KOMGA_KEY"]!), transport: LoggingTransport())
        var filters = try await source.filters()
        let read = try #require(filters.firstIndex { $0.id == "read" })
        guard case .select(let options, _) = filters[read].control else { Issue.record("Not a menu"); return }
        filters[read].control = .select(options: options, index: 3)
        #expect(try await source.search("", filters: filters, page: 0).items.isEmpty)
        filters[read].control = .select(options: options, index: 1)
        let library = try #require(filters.firstIndex { $0.id == "library" })
        guard case .group(var members) = filters[library].control else { Issue.record("Not a group"); return }
        members[0].control = .toggle(true)
        filters[library].control = .group(members)
        #expect(try await source.search("", filters: filters, page: 0).items.count == 2)
    }

    @Test func kavita() async throws {
        let source = KavitaSource(id: .init(rawValue: "v"), name: "Kavita", base: url(5000), apiKey: env["KAVITA_KEY"]!, transport: LoggingTransport())
        try await source.check()
        try await exercise(source)
        let wrong = KavitaSource(id: .init(rawValue: "v"), name: "Kavita", base: url(5000), apiKey: "wrong", transport: LoggingTransport())
        await #expect(throws: SourceError.notSignedIn) { try await wrong.check() }
    }

    @Test func suwayomi() async throws {
        let server = SuwayomiServer(base: url(4567), login: login, transport: LoggingTransport())
        let info = try #require(try await server.sources().first { $0.id == "0" })
        try await exercise(SuwayomiSource(id: .init(rawValue: "s"), info: info, server: server))
        #expect(try await server.stores().isEmpty)
        // The built-in source may have no options, but the server still checks both requests against its schema.
        let source = SuwayomiSource(id: .init(rawValue: "s"), info: info, server: server)
        let options = try await source.options()
        print("Options on the local source: \(options)")
        if let option = options.first { #expect(try await source.save(option).count == options.count) } else {
            for value in [SourceOption.Value.toggle(true), .checkBox(true), .text("a"), .choice("a", from: []), .choices(["a"], from: [])] {
                do {
                    _ = try await source.save(SourceOption(id: 0, title: "", summary: "", isEnabled: true, value: value))
                    Issue.record("There is no option to save")
                } catch SourceError.service(let message) {
                    print("Reply to a missing option: \(message)")
                    #expect(!message.contains("Validation") && !message.contains("ariable"))
                }
            }
        }
        #expect(try await !server.icons.imageData(#require(source.icon)).isEmpty)
        await #expect(throws: (any Error).self) { try await server.addStore("http://localhost:1/index.min.json") }
        await #expect(throws: SourceError.notSignedIn) { try await SuwayomiServer(base: url(4567), login: .none, transport: LoggingTransport()).check() }
        await #expect(throws: SourceError.notSignedIn) {
            try await SuwayomiServer(base: url(4567), login: .password(user: "tester", password: "wrong"), transport: LoggingTransport()).check()
        }
    }

    @Test(arguments: [4568, 4569]) func suwayomiOtherSignIns(port: Int) async throws {
        try await SuwayomiServer(base: url(port), login: login, transport: LoggingTransport()).check()
        await #expect(throws: SourceError.notSignedIn) {
            try await SuwayomiServer(base: url(port), login: .password(user: "tester", password: "wrong"), transport: LoggingTransport()).check()
        }
    }
}

/// Run by hand, to respect MangaDex's limits.
@Suite(.enabled(if: env["TEST_MANGADEX"] != nil), .serialized)
struct LiveMangaDexTests {
    @Test func browseAndRead() async throws {
        let source = MangaDexSource(options: .init(dataSaver: true))
        let popular = try await source.browse(.popular, page: 0)
        #expect(popular.items.count == 30 && popular.hasMore)
        #expect(Set(popular.items.map(\.id)).isDisjoint(with: try await source.browse(.popular, page: 1).items.map(\.id)))
        #expect(try await !source.browse(.latest, page: 0).items.isEmpty)
        var filters = try await source.filters()
        #expect(filters.count >= 6)
        filters[0].control = .sort(options: [], index: 3, ascending: false)
        #expect(try await !source.search("sea", filters: filters, page: 0).items.isEmpty)
        for manga in popular.items.prefix(8) {
            let chapters = try await source.chapters(mangaID: manga.id)
            guard let chapter = chapters.last(where: { $0.externalURL == nil }) else { continue }
            let details = try await source.details(mangaID: manga.id)
            #expect(!details.authors.isEmpty && !details.genres.isEmpty)
            #expect(try await !source.imageData(#require(manga.cover)).isEmpty)
            let pages = try await source.pages(chapterID: chapter.id)
            #expect(try await source.imageData(#require(pages.first)).count > 1000)
            return
        }
        Issue.record("None of the first titles had a readable chapter")
    }
}
