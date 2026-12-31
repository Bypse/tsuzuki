import SourceKit
import SwiftUI
import UIKit

/// How far the reader has been dragged toward closing.
@MainActor @Observable
final class CloseDrag {
    var offset = CGSize.zero
    var isClosing = false
}

/// Watches for the swipe that closes the reader, without getting in the way of turning pages.
@MainActor
final class CloseGesture: NSObject, UIGestureRecognizerDelegate {
    enum Event { case moved(CGSize), released(CGSize, velocity: CGSize), cancelled }

    /// Which swipes close, given how pages turn.
    enum Style {
        /// Sideways from anywhere.
        case sideways
        /// Pages turn sideways, so only from the left edge, or by pulling down.
        case edgeOrDown
    }

    private let style: Style
    private let isAllowed: () -> Bool
    private var isDown = false
    var onEvent: (Event) -> Void = { _ in }

    init(on view: UIView, style: Style, isAllowed: @escaping () -> Bool) {
        self.style = style
        self.isAllowed = isAllowed
        super.init()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    nonisolated static func begins(style: Style, start: CGPoint, velocity: CGPoint, width: CGFloat) -> (closes: Bool, isDown: Bool) {
        let sideways = velocity.x > 0 && velocity.x > abs(velocity.y) * 1.4
        switch style {
        case .sideways: return (sideways, false)
        case .edgeOrDown:
            let down = velocity.y > 0 && velocity.y > abs(velocity.x) * 1.4
            // Wider on iPad, where dragging a window's very edge resizes it.
            return ((sideways && start.x < max(32, width * 0.08)) || down, down)
        }
    }

    /// Whether letting go here closes the reader.
    nonisolated static func closes(distance: CGFloat, velocity: CGFloat, length: CGFloat) -> Bool {
        velocity > -150 && (distance > length * 0.33 || (velocity > 700 && distance > 30))
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view, isAllowed() else { return false }
        let location = pan.location(in: view), moved = pan.translation(in: view)
        let result = Self.begins(style: style, start: CGPoint(x: location.x - moved.x, y: location.y - moved.y), velocity: pan.velocity(in: view),
                                 width: view.bounds.width)
        isDown = result.isDown
        return result.closes
    }

    /// Scrolling waits for this gesture to decline, which it does as soon as the finger's direction is known.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        // Measured in the window, because the view itself moves.
        let moved = pan.translation(in: nil), speed = pan.velocity(in: nil)
        let offset = isDown ? CGSize(width: 0, height: max(0, moved.y)) : CGSize(width: max(0, moved.x), height: 0)
        switch pan.state {
        case .began, .changed: onEvent(.moved(offset))
        case .ended: onEvent(.released(offset, velocity: isDown ? CGSize(width: 0, height: speed.y) : CGSize(width: speed.x, height: 0)))
        case .cancelled, .failed: onEvent(.cancelled)
        default: break
        }
    }
}

/// Moves the reader with the finger and shows the page underneath.
struct CloseMotion: ViewModifier {
    let drag: CloseDrag
    let size: CGSize

    func body(content: Content) -> some View {
        let progress = min(1, max(drag.offset.width / max(1, size.width), drag.offset.height / max(1, size.height)))
        content
            .offset(drag.offset)
            .background { Color.black.opacity(0.55 * (1 - progress)).ignoresSafeArea() }
    }
}
