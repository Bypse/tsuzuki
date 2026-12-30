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
