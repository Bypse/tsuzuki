import Foundation
import SourceKit

/// What a category that fills itself contains. Manga have to meet every part of it.
public struct SmartRule: Codable, Hashable, Sendable {
    public enum Condition: String, CaseIterable, Sendable {
        case unread, notStarted, almostFinished, caughtUp, notReadLately, addedLately, newChapters, downloaded, completed
    }

    public var conditions: Set<Condition>
    public var genre: String?
    public var sourceID: String?

    public init(conditions: Set<Condition> = [], genre: String? = nil, sourceID: String? = nil) {
        (self.conditions, self.genre, self.sourceID) = (conditions, genre, sourceID)
    }

    public var isEmpty: Bool { conditions.isEmpty && genre == nil && sourceID == nil }

    enum CodingKeys: String, CodingKey { case conditions, genre, sourceID }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Conditions from a newer version are left out rather than making the category unreadable.
        conditions = Set(try values.decode([String].self, forKey: .conditions).compactMap(Condition.init))
        genre = try values.decodeIfPresent(String.self, forKey: .genre)
        sourceID = try values.decodeIfPresent(String.self, forKey: .sourceID)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(conditions.map(\.rawValue).sorted(), forKey: .conditions)
        try values.encodeIfPresent(genre, forKey: .genre)
        try values.encodeIfPresent(sourceID, forKey: .sourceID)
    }

    public func matches(_ item: ShelfItem, now: Date = Date()) -> Bool {
        // A rule without any parts would otherwise contain everything.
        guard !isEmpty else { return false }
        if let genre, !item.manga.genres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) { return false }
        if let sourceID, item.manga.sourceID != sourceID { return false }
        let read = item.total - item.unread, month: TimeInterval = 30 * 86400
        return conditions.allSatisfy { condition in
            switch condition {
            case .unread: item.unread > 0
            case .notStarted: read == 0 && item.manga.lastReadAt == nil
            case .almostFinished: item.unread > 0 && Double(read) >= Double(item.total) * 0.8
            case .caughtUp: item.total > 0 && item.unread == 0
            case .notReadLately: (item.manga.lastReadAt ?? item.manga.addedAt ?? .distantPast) < now - month
            case .addedLately: (item.manga.addedAt ?? .distantPast) > now - month
            case .newChapters: (item.newestChapter ?? .distantPast) > now - 7 * 86400
            case .downloaded: item.downloaded > 0
            case .completed: item.manga.status == .completed
            }
        }
    }
}
