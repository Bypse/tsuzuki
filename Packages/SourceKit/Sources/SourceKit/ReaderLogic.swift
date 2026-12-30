import Foundation

public enum SpreadLayout {
    /// Groups pages for side-by-side reading. The first page stands alone, as a cover does, unless `offset` is set.
    /// Wide pages, which are already full spreads, always stand alone.
    public static func groups(count: Int, wide: Set<Int> = [], offset: Bool = false) -> [[Int]] {
        var result: [[Int]] = []
        var page = 0
        while page < count {
            let isCover = page == 0 && !offset
            if isCover || wide.contains(page) || page + 1 >= count || wide.contains(page + 1) {
                result.append([page])
                page += 1
            } else {
                result.append([page, page + 1])
                page += 2
            }
        }
        return result
    }
}

public enum TapZones: String, Codable, CaseIterable, Sendable {
    case edges, lShape, off
}

public enum TapAction: Sendable { case previous, next, menu }

public extension TapZones {
    /// What a tap does. `x` and `y` run from 0 to 1, starting at the top left.
    func action(x: Double, y: Double, direction: ReadingDirection, swapped: Bool) -> TapAction {
        let side: TapAction
        switch self {
        case .off: return .menu
        case .edges:
            if x < 0.3 { side = .previous } else if x > 0.7 { side = .next } else { return .menu }
        case .lShape:
            if (0.3...0.7).contains(x), (0.3...0.7).contains(y) { return .menu }
            side = y < 0.3 || (x < 0.3 && y <= 0.7) ? .previous : .next
        }
        let flips = (direction == .rightToLeft) != swapped
        return flips ? (side == .next ? .previous : .next) : side
    }
}
