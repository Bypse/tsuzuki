import Foundation

public enum TriState: String, Codable, Sendable, CaseIterable {
    case ignore, include, exclude
}

/// A search filter. The value lives inside `control`, so the UI edits a copy and hands it back.
public struct SourceFilter: Identifiable, Hashable, Sendable {
    public indirect enum Control: Hashable, Sendable {
        case header
        case separator
        case toggle(Bool)
        case triState(TriState)
        case text(String)
        case select(options: [String], index: Int)
        case sort(options: [String], index: Int, ascending: Bool)
        case group([SourceFilter])
    }

    public let id: String
    public let name: String
    public var control: Control

    public init(id: String, name: String, control: Control) {
        self.id = id
        self.name = name
        self.control = control
    }
}
