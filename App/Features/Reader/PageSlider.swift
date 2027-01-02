import SwiftUI

/// Moves through a chapter. The system's slider can miss the moment it's let go, or report a value afterwards;
/// here a position other than the current page only exists while a finger is down.
struct PageSlider: View {
    let page: Int
    let count: Int
    /// Runs from right to left, like the pages.
    let isReversed: Bool
    let onHold: () -> Void
    let onMove: (Int) -> Void
    let onStep: (Int) -> Void

    @GestureState private var held: Int?

    private static let thumb = CGSize(width: 38, height: 24)
    private var shown: Int { held ?? page }

    var body: some View {
        HStack(spacing: 12) {
            Text("\(shown + 1)").frame(minWidth: 24).accessibilityHidden(true)
            GeometryReader { geometry in track(width: geometry.size.width, height: geometry.size.height) }
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityRepresentation {
                    Slider(value: .constant(Double(shown)), in: 0...Double(max(1, count - 1))) { Text("Page") }
                        .accessibilityValue("Page \(shown + 1) of \(count)")
                        .accessibilityAdjustableAction { onStep($0 == .increment ? 1 : -1) }
                }
            Text("\(count)").frame(minWidth: 24).accessibilityHidden(true)
        }
    }

    private func track(width: CGFloat, height: CGFloat) -> some View {
        let x = Self.position(of: shown, count: count, width: width, isReversed: isReversed)
        return ZStack(alignment: .leading) {
            Capsule().fill(.fill.secondary).frame(height: 6)
            Capsule().fill(.tint).frame(width: isReversed ? max(0, width - x) : x, height: 6).offset(x: isReversed ? x : 0)
            Capsule().fill(.white).shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .frame(width: Self.thumb.width, height: Self.thumb.height).offset(x: x - Self.thumb.width / 2)
        }
        .frame(width: width, height: height).contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .updating($held) { value, held, _ in held = target(value, width: width) }
            .onChanged { _ in onHold() }
            .onEnded { value in
                let new = target(value, width: width)
                if new != page { onMove(new) }
            })
    }

    private func target(_ value: DragGesture.Value, width: CGFloat) -> Int {
        Self.page(from: value.startLocation.x, to: value.location.x, current: page, count: count, width: width, isReversed: isReversed)
    }

    /// The middle of the thumb for a page.
    static func position(of page: Int, count: Int, width: CGFloat, isReversed: Bool) -> CGFloat {
        let fraction = CGFloat(min(max(0, page), max(0, count - 1))) / CGFloat(max(1, count - 1))
        return thumb.width / 2 + max(0, width - thumb.width) * (isReversed ? 1 - fraction : fraction)
    }

    /// Dragging the thumb moves it by as much as the finger moved; touching the track goes straight there.
    static func page(from start: CGFloat, to end: CGFloat, current: Int, count: Int, width: CGFloat, isReversed: Bool) -> Int {
        let middle = position(of: current, count: count, width: width, isReversed: isReversed)
        let x = abs(start - middle) <= thumb.width / 2 + 6 ? middle + end - start : end
        let fraction = min(1, max(0, (x - thumb.width / 2) / max(1, width - thumb.width)))
        return Int(((isReversed ? 1 - fraction : fraction) * CGFloat(max(0, count - 1))).rounded())
    }
}
