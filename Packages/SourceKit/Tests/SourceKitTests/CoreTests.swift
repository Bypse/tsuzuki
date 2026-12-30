import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SourceKit

@Suite struct CoreTests {
    @Test func rateLimiterSpacesOutCalls() async throws {
        let limiter = RateLimiter(limit: 3, interval: .milliseconds(200))
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<7 { group.addTask { try await limiter.acquire() } }
                try await group.waitForAll()
            }
        }
        // Seven calls at three per window need two full windows.
        #expect(elapsed >= .milliseconds(400))
    }

    @Test func retriesReadsButNotWrites() async throws {
        let flaky = FakeTransport { _, count in count == 1 ? (503, [:], "") : (200, [:], "ok") }
        let data = try await HTTPClient(transport: flaky).data(URL(string: "https://example.com")!)
        #expect(String(decoding: data, as: UTF8.self) == "ok")

        let down = FakeTransport { _, _ in (503, [:], "") }
        await #expect(throws: SourceError.server(status: 503)) {
            try await HTTPClient(transport: down).data(URL(string: "https://example.com")!, method: "POST", body: Data())
        }
        #expect(await down.requests.count == 1)
    }

    @Test func buildsAddresses() {
        let base = URL(string: "http://nas:25600/komga")!
        #expect(base.endpoint("api/x", [("q", "a+b & c")]).absoluteString == "http://nas:25600/komga/api/x?q=a%2Bb%20%26%20c")
        #expect(URL(string: "https://a.com")!.sharesOrigin(with: URL(string: "https://a.com:443/x")!))
        #expect(!URL(string: "https://a.com")!.sharesOrigin(with: URL(string: "http://a.com")!))
    }

    @Test(arguments: [("192.168.1.5:4567", "http://192.168.1.5:4567"), (" https://manga.example.com/ ", "https://manga.example.com")])
    func parsesServerAddress(text: String, expected: String) {
        #expect(ServerAddress.parse(text)?.absoluteString == expected)
    }

    @Test(arguments: ["", "ftp://nas", "http://user:pw@nas", "http://"])
    func rejectsBadAddress(text: String) { #expect(ServerAddress.parse(text) == nil) }

    @Test(arguments: [("http://192.168.0.2", false), ("http://nas", false), ("http://nas.local", false), ("http://100.100.1.1", false),
                      ("http://172.32.0.1", true), ("http://manga.example.com", true), ("https://manga.example.com", false)])
    func flagsExposedServers(url: String, exposed: Bool) { #expect(ServerAddress.isExposed(URL(string: url)!) == exposed) }

    @Test func parsesDates() {
        #expect(Dates.parse("2024-01-02")?.timeIntervalSince1970 == 1_704_153_600)
        #expect(Dates.parse("2024-01-02T00:00:00.1234567") == Dates.parse("2024-01-02T00:00:00Z"))
        #expect(Dates.parse("2024-01-02T01:00:00+01:00") == Dates.parse("2024-01-02"))
        #expect(Dates.parse("0001-01-01T00:00:00") == nil)
        #expect(Dates.parse("soon") == nil)
    }

    @Test func ordersAndStepsThroughChapters() {
        func chapter(_ id: String, _ number: Double?, _ group: String) -> ChapterInfo {
            ChapterInfo(id: id, mangaID: "m", title: "", number: number, group: group)
        }
        let list = ChapterOrder.newestFirst([
            chapter("1a", 1, "A"), chapter("10a", 10, "A"), chapter("2b", 2, "B"), chapter("2a", 2, "A"), chapter("x", nil, "A"),
        ])
        #expect(list.map(\.id) == ["x", "10a", "2b", "2a", "1a"])
        let first = list.last!
        let second = ChapterOrder.next(after: first, in: list)!
        #expect(second.id == "2a")
        #expect(ChapterOrder.next(after: second, in: list)?.id == "10a")
        #expect(ChapterOrder.previous(before: second, in: list)?.id == "1a")
        #expect(ChapterOrder.previous(before: first, in: list) == nil)
    }
}
