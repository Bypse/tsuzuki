import Foundation

/// One setting that an extension offers.
public struct SourceOption: Identifiable, Hashable, Sendable {
    public struct Choice: Hashable, Sendable {
        public let value, name: String
        public init(value: String, name: String) { (self.value, self.name) = (value, name) }
    }

    public enum Value: Hashable, Sendable {
        case toggle(Bool)
        case checkBox(Bool)
        case text(String)
        case choice(String, from: [Choice])
        case choices(Set<String>, from: [Choice])
    }

    /// Position in the extension's list, which is how the server addresses it.
    public let id: Int
    public let title: String
    public let summary: String
    public let isEnabled: Bool
    public var value: Value
}

struct SuwaOption: Decodable {
    let type: String
    let title, summary, text, textDefault: String?
    let visible, enabled, on, onDefault: Bool?
    let entries, entryValues, chosen, chosenDefault: [String]?

    static let fields = """
        type: __typename
        ... on SwitchPreference { title summary visible enabled on: currentValue onDefault: default }
        ... on CheckBoxPreference { title summary visible enabled on: currentValue onDefault: default }
        ... on EditTextPreference { title summary visible enabled text: currentValue textDefault: default }
        ... on ListPreference { title summary visible enabled text: currentValue textDefault: default entries entryValues }
        ... on MultiSelectListPreference { title summary visible enabled chosen: currentValue chosenDefault: default entries entryValues }
        """

    func option(at index: Int) -> SourceOption? {
        guard visible != false else { return nil }
        let choices = zip(entryValues ?? [], entries ?? []).map { SourceOption.Choice(value: $0, name: $1) }
        let current = text ?? textDefault ?? ""
        let value: SourceOption.Value
        switch type {
        case "SwitchPreference": value = .toggle(on ?? onDefault ?? false)
        case "CheckBoxPreference": value = .checkBox(on ?? onDefault ?? false)
        case "EditTextPreference": value = .text(current)
        case "ListPreference": value = .choice(current, from: choices)
        case "MultiSelectListPreference": value = .choices(Set(chosen ?? chosenDefault ?? []), from: choices)
        default: return nil
        }
        // Android replaces %s with the chosen entry.
        let note = (summary ?? "").replacingOccurrences(of: "%s", with: choices.first { $0.value == current }?.name ?? current)
        return SourceOption(id: index, title: title ?? "Option \(index + 1)", summary: note, isEnabled: enabled ?? true, value: value)
    }
}

extension SourceOption {
    var change: [String: Any] {
        switch value {
        case .toggle(let on): ["position": id, "switchState": on]
        case .checkBox(let on): ["position": id, "checkBoxState": on]
        case .text(let text): ["position": id, "editTextState": text]
        case .choice(let chosen, _): ["position": id, "listState": chosen]
        case .choices(let chosen, _): ["position": id, "multiSelectState": chosen.sorted()]
        }
    }
}

public extension SuwayomiSource {
    func options() async throws -> [SourceOption] {
        struct Reply: Decodable { struct Box: Decodable { let preferences: [SuwaOption] }; let source: Box }
        return try await server.run("query($id: LongString!) { source(id: $id) { preferences { \(SuwaOption.fields) } } }",
                                    ["id": info.id], as: Reply.self).source.preferences.enumerated().compactMap { $1.option(at: $0) }
    }

    /// Saves one option and returns them all, because changing one can affect others.
    func save(_ option: SourceOption) async throws -> [SourceOption] {
        struct Reply: Decodable { struct Box: Decodable { let preferences: [SuwaOption] }; let updateSourcePreference: Box }
        return try await server.run("""
            mutation($input: UpdateSourcePreferenceInput!) { updateSourcePreference(input: $input) { preferences { \(SuwaOption.fields) } } }
            """, ["input": ["source": info.id, "change": option.change] as [String: Any]], as: Reply.self)
            .updateSourcePreference.preferences.enumerated().compactMap { $1.option(at: $0) }
    }
}
