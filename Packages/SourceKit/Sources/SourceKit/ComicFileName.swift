import Foundation

/// Works out what a comic file is from its name, such as "Title v02 ch 12.5 [Group].cbz".
public struct ComicFileName: Hashable, Sendable {
    public var chapter: Double?
    public var volume: String?
    /// A number at the end without "ch" or "vol" in front, which may also be part of the title.
    public var trailingNumber: Double?
    /// The name without numbers, or the whole name if nothing else is left.
    public var series: String
    /// What follows the chapter number, such as "The Fall" in "Title ch 3 - The Fall".
    public var title = ""

    private static let number = #"[\s._-]*([0-9]+(?:\.[0-9]+)?)"#

    /// `name` comes without its file extension.
    public init(_ name: String) {
        let plain = name.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|\{[^}]*\}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        var end = plain.endIndex, rest = plain.endIndex
        let marks = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-.,:"))
        func find(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)),
                  let whole = Range(match.range, in: plain), let digits = Range(match.range(at: 1), in: plain) else { return nil }
            end = min(end, whole.lowerBound)
            rest = whole.upperBound
            return String(plain[digits])
        }
        chapter = find(#"(?:(?<![a-z])(?:chapter|chap|ch|c|episode|ep)|#)"# + Self.number).flatMap(Double.init)
        if chapter != nil { title = plain[rest...].trimmingCharacters(in: marks) }
        volume = find(#"(?<![a-z])(?:volume|vol|v)"# + Self.number).map { value in
            Double(value).map { $0.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) } ?? value
        }
        if chapter == nil, volume == nil { trailingNumber = find(#"(?<![0-9a-z.])([0-9]+(?:\.[0-9]+)?)$"#).flatMap(Double.init) }
        let start = plain[..<end].trimmingCharacters(in: marks)
        series = start.isEmpty ? name : start
    }
}
