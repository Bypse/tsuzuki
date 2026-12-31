import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SourceKit

@Suite struct MangaDexTests {
    @Test func readsListsWithEmptyTranslations() async throws {
        let transport = FakeTransport { _, _ in (200, [:], """
            {"total": 31, "data": [{"id": "m1", "attributes": {"title": {"ja-ro": "Umi"}, "altTitles": [{"en": "The Sea"}], "description": []},
             "relationships": [{"id": "c", "type": "cover_art", "attributes": {"fileName": "a.png"}}]}]}
            """) }
        let page = try await MangaDexSource(transport: transport).browse(.popular, page: 0)
        #expect(page.items.first?.title == "The Sea")
        #expect(page.items.first?.cover?.url.absoluteString == "https://uploads.mangadex.org/covers/m1/a.png.512.jpg")
        #expect(page.hasMore)
        let url = try #require(await transport.requests.first?.url?.absoluteString.removingPercentEncoding)
        #expect(url.contains("contentRating[]=safe") && !url.contains("erotica"))
    }

    @Test func renewsExpiredPageLinks() async throws {
        let transport = FakeTransport { request, _ in
            let url = request.url!.absoluteString
            if url.contains("at-home") { return (200, [:], #"{"baseUrl": "https://new.example", "chapter": {"hash": "h", "data": ["1.png"], "dataSaver": ["1.jpg"]}}"#) }
            if url.contains("old.example") { return (403, [:], "") }
            return (200, [:], "image")
        }
        let old = ImageRef(url: URL(string: "https://old.example/data/h/1.png")!, chapterID: "c", index: 0)
        let data = try await MangaDexSource(transport: transport).imageData(old)
        #expect(String(decoding: data, as: UTF8.self) == "image")
        #expect(await transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    @Test func reportsOnlyVolunteerServers() {
        #expect(MangaDexSource.needsReport(URL(string: "https://abc.mangadex.network/x")!))
        #expect(!MangaDexSource.needsReport(URL(string: "https://uploads.mangadex.org/x")!))
        #expect(MangaDexSource.needsReport(URL(string: "https://notmangadex.org/x")!))
    }

    @Test func turnsFiltersIntoQuery() {
        let filters: [SourceFilter] = [
            .init(id: "sort", name: "", control: .sort(options: [], index: 0, ascending: false)),
            .init(id: "tag.genre", name: "", control: .group([
                .init(id: "t1", name: "", control: .triState(.include)), .init(id: "t2", name: "", control: .triState(.exclude)),
                .init(id: "t3", name: "", control: .triState(.ignore)),
            ])),
        ]
        let items = MangaDexSource.queryItems(for: filters, hasQuery: false).map { "\($0.0)=\($0.1)" }
        #expect(items == ["order[followedCount]=desc", "includedTags[]=t1", "excludedTags[]=t2"])
    }
}

@Suite struct ServerTests {
    @Test func komgaSendsOneBasedProgress() async throws {
        let transport = FakeTransport { _, _ in (204, [:], "") }
        let source = KomgaSource(id: .init(rawValue: "k"), name: "K", base: URL(string: "http://nas")!, login: .apiKey("key"), transport: transport)
        try await source.setProgress(.init(page: 4, isCompleted: false), chapterID: "b", mangaID: "s")
        let request = try #require(await transport.requests.first)
        #expect(request.httpMethod == "PATCH" && request.value(forHTTPHeaderField: "X-API-Key") == "key")
        #expect(object(request.httpBody)["page"] as? Int == 5)
    }

    @Test func neverSendsKeysToOtherHosts() async throws {
        let transport = FakeTransport { _, _ in (200, [:], "x") }
        let base = URL(string: "http://nas")!
        let sources: [any MangaSource] = [
            KomgaSource(id: .init(rawValue: "k"), name: "K", base: base, login: .apiKey("key"), transport: transport),
            KavitaSource(id: .init(rawValue: "v"), name: "V", base: base, apiKey: "key", transport: transport),
        ]
        for source in sources {
            await #expect(throws: SourceError.forbidden) { try await source.imageData(ImageRef(url: URL(string: "http://evil/x")!)) }
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func suwayomiSignsInOnceAfterRejection() async throws {
        let transport = FakeTransport { request, _ in
            let query = object(request.httpBody)["query"] as? String ?? ""
            if query.contains("login(") { return (200, [:], #"{"data": {"login": {"accessToken": "token"}}}"#) }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer token" else { return (401, [:], "") }
            return (200, [:], #"{"data": {"sources": {"nodes": []}}}"#)
        }
        let server = SuwayomiServer(base: URL(string: "http://nas:4567")!, login: .password(user: "u", password: "p"), transport: transport)
        #expect(try await server.sources().isEmpty)
        #expect(try await server.sources().isEmpty)
        #expect(await transport.requests.count == 5)
    }

    @Test func suwayomiFallsBackToTheLoginPage() async throws {
        let transport = FakeTransport { request, count in
            if request.url?.path() == "/login.html" { return (200, [:], #"<input type="hidden" name="csrf-token" value="abc"/>"#) }
            return count < 5 ? (200, [:], #"{"errors": [{"message": "Unauthorized"}]}"#) : (200, [:], #"{"data": {"sources": {"nodes": []}}}"#)
        }
        let server = SuwayomiServer(base: URL(string: "http://nas:4567")!, login: .password(user: "u", password: "a&b"), transport: transport)
        #expect(try await server.sources().isEmpty)
        let form = await transport.requests[3]
        #expect(form.httpBody.map { String(decoding: $0, as: UTF8.self) } == "user=u&pass=a%26b&csrf-token=abc")
        #expect(await transport.requests.last?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func suwayomiReportsAWrongBasicLogin() async throws {
        let transport = FakeTransport { _, _ in (404, ["WWW-Authenticate": "Basic"], "Not Found") }
        let server = SuwayomiServer(base: URL(string: "http://nas:4567")!, login: .password(user: "u", password: "p"), transport: transport)
        await #expect(throws: SourceError.notSignedIn) { try await server.check() }
    }

    @Test func suwayomiShowsUsefulErrors() async throws {
        let transport = FakeTransport { _, _ in (200, [:], #"{"data": null, "errors": [{"message": "Exception while fetching data (/a/b) : Site is down"}]}"#) }
        let server = SuwayomiServer(base: URL(string: "http://nas")!, login: .none, transport: transport)
        await #expect(throws: SourceError.service("Site is down")) { try await server.sources() }
    }

    @Test func suwayomiResolvesPathsInSubfolders() {
        let server = SuwayomiServer(base: URL(string: "http://nas/manga")!, login: .none)
        #expect(server.resolve("/api/v1/x?y=1")?.absoluteString == "http://nas/manga/api/v1/x?y=1")
        #expect(server.resolve("/manga/api/v1/x")?.absoluteString == "http://nas/manga/api/v1/x")
    }

    @Test func suwayomiAddressesNestedFilters() throws {
        let group = SourceFilter(id: "2", name: "", control: .group([
            .init(id: "2.0", name: "", control: .toggle(true)), .init(id: "2.1", name: "", control: .triState(.exclude)),
        ]))
        let changes = SuwayomiSource.changes([group])
        #expect(changes.count == 2 && changes.allSatisfy { $0["position"] as? Int == 2 })
        let inner = try #require(changes[1]["groupChange"] as? [String: Any])
        #expect(inner["position"] as? Int == 1 && inner["triState"] as? String == "EXCLUDE")
    }
}

@Suite struct SourceOptionTests {
    @Test func readsEveryKindOfOption() throws {
        let json = """
            [{"type":"SwitchPreference","title":"Data saver","summary":"Smaller","visible":true,"enabled":true,"on":null,"onDefault":true},
             {"type":"CheckBoxPreference","title":"Hidden","summary":null,"visible":false,"enabled":true,"on":true,"onDefault":false},
             {"type":"EditTextPreference","title":"Address","summary":null,"visible":true,"enabled":false,"text":"x","textDefault":""},
             {"type":"ListPreference","title":"Quality","summary":"Now %s","visible":true,"enabled":true,"text":"2","textDefault":"1","entries":["Low","High"],"entryValues":["1","2"]},
             {"type":"MultiSelectListPreference","title":"Types","summary":"","visible":true,"enabled":true,"chosen":null,"chosenDefault":["b"],"entries":["A","B"],"entryValues":["a","b"]}]
            """
        let options = try JSONDecoder().decode([SuwaOption].self, from: Data(json.utf8)).enumerated().compactMap { $1.option(at: $0) }
        #expect(options.map(\.id) == [0, 2, 3, 4])
        #expect(options[0].value == .toggle(true) && !options[1].isEnabled && options[2].summary == "Now High")
        let choices = [SourceOption.Choice(value: "a", name: "A"), .init(value: "b", name: "B")]
        #expect(options[3].value == .choices(["b"], from: choices))
        #expect(options[3].change["multiSelectState"] as? [String] == ["b"] && options[3].change["position"] as? Int == 4)
    }

    @Test(arguments: [("null", "The server ran into a problem with this request."), ("No such option", "No such option")])
    func failuresGiveTheServersReason(message: String, expected: String) async throws {
        let reply = #"{"data":{"updateSourcePreference":null},"errors":[{"message":"Exception while fetching data (/updateSourcePreference) : \#(message)\r\n\r\njava.lang.Exception\n\tat a.b"}]}"#
        let server = SuwayomiServer(base: URL(string: "http://a.test")!, login: .none, transport: FakeTransport { _, _ in (200, [:], reply) })
        let info = SuwayomiSourceInfo(id: "1", name: "A", displayName: "A", lang: "en", iconUrl: "", contentWarning: "SAFE", supportsLatest: true)
        let source = SuwayomiSource(id: .init(rawValue: "s"), info: info, server: server)
        await #expect(throws: SourceError.service(expected)) {
            try await source.save(SourceOption(id: 0, title: "", summary: "", isEnabled: true, value: .toggle(true)))
        }
    }

    /// Servers saved by version 1.0 don't have the newer field.
    @Test func oldSavedSourcesStillLoad() throws {
        let json = #"{"id":"1","name":"A","displayName":"A (EN)","lang":"en","iconUrl":"/i","contentWarning":"SAFE","supportsLatest":true}"#
        #expect(try JSONDecoder().decode(SuwayomiSourceInfo.self, from: Data(json.utf8)).isConfigurable == nil)
    }
}
