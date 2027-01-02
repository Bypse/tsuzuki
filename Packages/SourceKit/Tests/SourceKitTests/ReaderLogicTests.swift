import Testing
@testable import SourceKit

@Suite struct ReaderLogicTests {
    @Test func groupsPagesIntoSpreads() {
        #expect(SpreadLayout.groups(count: 0) == [])
        #expect(SpreadLayout.groups(count: 6) == [[0], [1, 2], [3, 4], [5]])
        #expect(SpreadLayout.groups(count: 4, offset: true) == [[0, 1], [2, 3]])
        #expect(SpreadLayout.groups(count: 7, wide: [2]) == [[0], [1], [2], [3, 4], [5, 6]])
    }

    @Test func everyPageAppearsOnce() {
        for count in 0..<20 {
            for wide in [Set<Int>(), [0], [3, 4], [count - 1]] {
                for offset in [true, false] {
                    #expect(SpreadLayout.groups(count: count, wide: wide, offset: offset).flatMap(\.self) == Array(0..<count))
                }
            }
        }
    }

    @Test func tapsFollowTheReadingDirection() {
        #expect(TapZones.edges.action(x: 0.1, y: 0.5, direction: .rightToLeft, swapped: false) == .next)
        #expect(TapZones.edges.action(x: 0.1, y: 0.5, direction: .leftToRight, swapped: false) == .previous)
        #expect(TapZones.edges.action(x: 0.1, y: 0.5, direction: .rightToLeft, swapped: true) == .previous)
        #expect(TapZones.edges.action(x: 0.5, y: 0.1, direction: .webtoon, swapped: false) == .menu)
        #expect(TapZones.lShape.action(x: 0.5, y: 0.9, direction: .webtoon, swapped: false) == .next)
        #expect(TapZones.lShape.action(x: 0.5, y: 0.1, direction: .webtoon, swapped: false) == .previous)
        #expect(TapZones.off.action(x: 0, y: 0, direction: .webtoon, swapped: false) == .menu)
    }
}

@Suite struct ComicFileNameTests {
    @Test func titles() {
        #expect(ComicFileName("Saga ch 3 - The Fall [Group]").title == "The Fall")
        #expect(ComicFileName("Saga v1 ch 3").title.isEmpty && ComicFileName("Saga 3").title.isEmpty)
    }

    @Test(arguments: [
        ("One Piece v02 ch 12.5 [Group]", 12.5, "2", nil, "One Piece"), ("Chapter 003", 3, nil, nil, "Chapter 003"), ("Title_c014_(2019)", 14, nil, nil, "Title"),
        ("Berserk Vol. 1", nil, "1", nil, "Berserk"), ("Saga #7", 7, nil, nil, "Saga"), ("012", nil, nil, 12, "012"), ("Naruto - 700", nil, nil, 700, "Naruto"),
        ("Akira", nil, nil, nil, "Akira"), ("Magic 2 Kaito", nil, nil, nil, "Magic 2 Kaito"), ("20th Century Boys v1", nil, "1", nil, "20th Century Boys"),
    ] as [(String, Double?, String?, Double?, String)])
    func names(_ name: String, chapter: Double?, volume: String?, trailing: Double?, series: String) {
        let parsed = ComicFileName(name)
        #expect(parsed.chapter == chapter && parsed.volume == volume && parsed.trailingNumber == trailing && parsed.series == series, "\(parsed)")
    }
}
