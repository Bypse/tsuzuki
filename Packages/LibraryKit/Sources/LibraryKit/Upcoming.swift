import Foundation
import GRDB
import SourceKit

/// A guess at when a manga's next chapter arrives.
public struct UpcomingRelease: Hashable, Sendable, Identifiable {
    public var id: String { manga.id }
    public let manga: Manga
    public let lastRelease: Date
    /// Start of the expected day.
    public let date: Date
    /// Usual number of days between chapters.
    public let interval: Int
    /// The expected day has passed, so it could arrive any time.
    public let isLate: Bool
}

public enum ReleaseEstimate {
    public struct Result: Hashable, Sendable { public let date: Date; public let interval: Int; public let isLate: Bool }

    /// Works from the usual gap between recent release days. Returns nil if there are too few, or they're too irregular.
    public static func next(after releases: [Date], calendar: Calendar = .current, now: Date = Date()) -> Result? {
        // Chapters uploaded together count as one release.
        let days = Set(releases.map { calendar.startOfDay(for: $0) }).sorted().suffix(11)
        guard days.count >= 4, let last = days.last else { return nil }
        let gaps = zip(days, days.dropFirst()).compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }.sorted()
        let usual = gaps[gaps.count / 2]
        guard (1...62).contains(usual) else { return nil }
        let spread = gaps.map { abs($0 - usual) }.sorted()[gaps.count / 2]
        guard Double(spread) <= max(1, Double(usual) * 0.4), let expected = calendar.date(byAdding: .day, value: usual, to: last) else { return nil }
        let today = calendar.startOfDay(for: now)
        guard expected < today else { return Result(date: expected, interval: usual, isLate: false) }
        // Long overdue means a break, not a chapter that's about to arrive.
        let overdue = calendar.dateComponents([.day], from: expected, to: today).day ?? 0
        return overdue <= usual + 3 ? Result(date: today, interval: usual, isLate: true) : nil
    }
}

extension LibraryStore {
    public static func upcoming(_ db: Database, calendar: Calendar = .current, now: Date = Date()) throws -> [UpcomingRelease] {
        let manga = try Manga.filter(sql: "inLibrary AND status NOT IN ('completed', 'cancelled', 'hiatus')").fetchAll(db)
        let rows = try Row.fetchAll(db, sql: """
            SELECT chapter.mangaID AS manga, MIN(chapter.date) AS date FROM chapter JOIN manga ON manga.id = chapter.mangaID
            WHERE manga.inLibrary AND chapter.date IS NOT NULL GROUP BY chapter.mangaID, IFNULL(chapter.number, chapter.id)
            """)
        let dates = rows.reduce(into: [String: [Date]]()) { $0[$1["manga"], default: []].append($1["date"]) }
        return manga.compactMap { manga in
            guard let releases = dates[manga.id], let last = releases.max(),
                  let next = ReleaseEstimate.next(after: releases, calendar: calendar, now: now) else { return nil }
            return UpcomingRelease(manga: manga, lastRelease: last, date: next.date, interval: next.interval, isLate: next.isLate)
        }
        .sorted { ($0.date, $0.manga.title) < ($1.date, $1.manga.title) }
    }
}
