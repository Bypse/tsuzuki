import Foundation

/// Identifies which kind of service a manga comes from.
public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case mangaDex, suwayomi, komga, kavita
}
