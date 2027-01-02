import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A double tap that gives up sooner than usual, so single taps, which wait for it, stay quick.
final class DoubleTapGesture: UITapGestureRecognizer {
    private static let pause = 0.22
    private var wait: Task<Void, Never>?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        numberOfTapsRequired = 2
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        wait?.cancel()
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard state == .possible else { return }
        wait?.cancel()
        wait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pause))
            guard !Task.isCancelled, let self, state == .possible else { return }
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        wait?.cancel()
    }
}
