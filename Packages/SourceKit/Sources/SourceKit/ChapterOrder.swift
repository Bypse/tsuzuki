import Foundation

public enum ChapterOrder {
    /// Highest chapter number first. Unnumbered chapters go by date, ahead of numbered ones.
    public static func newestFirst(_ chapters: [ChapterInfo]) -> [ChapterInfo] {
        chapters.enumerated().sorted { a, b in
            switch (a.element.number, b.element.number) {
            case let (x?, y?) where x != y: return x > y
            case (nil, _?): return true
            case (_?, nil): return false
            default:
                let (x, y) = (a.element.date ?? .distantPast, b.element.date ?? .distantPast)
                return x == y ? a.offset < b.offset : x > y
            }
        }.map(\.element)
    }

    /// The chapter to open after `current` when reading forward, skipping other releases of the same number.
    /// Prefers the same scanlation group.
    public static func next(after current: ChapterInfo, in newestFirst: [ChapterInfo]) -> ChapterInfo? {
        step(from: current, through: Array(newestFirst.reversed()))
    }

    public static func previous(before current: ChapterInfo, in newestFirst: [ChapterInfo]) -> ChapterInfo? {
        step(from: current, through: newestFirst)
    }

    private static func step(from current: ChapterInfo, through ordered: [ChapterInfo]) -> ChapterInfo? {
        guard let index = ordered.firstIndex(where: { $0.id == current.id }) else { return nil }
        let rest = ordered[(index + 1)...].filter { $0.externalURL == nil && ($0.number == nil || $0.number != current.number) }
        guard let first = rest.first else { return nil }
        guard let number = first.number else { return first }
        return rest.first { $0.number == number && $0.group == current.group } ?? first
    }
}
