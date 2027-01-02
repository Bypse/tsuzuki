import SourceKit
import SwiftUI
import UIKit

/// Page-by-page reading in any direction.
struct PagedReader: UIViewControllerRepresentable {
    let model: ReaderModel
    let onTap: (TapAction) -> Void
    let onSwipe: () -> Void
    let onClose: (CloseGesture.Event) -> Void

    func makeUIViewController(context: Context) -> PagedReaderController {
        PagedReaderController(model: model, isVertical: model.direction == .vertical)
    }

    func updateUIViewController(_ controller: PagedReaderController, context: Context) {
        controller.loadViewIfNeeded()
        controller.onTap = onTap
        controller.onSwipe = onSwipe
        controller.closing?.onEvent = onClose
        // Reading these here makes SwiftUI call this again when they change.
        controller.refresh(.init(
            target: model.target, segments: model.segments.map(\.chapter.id), usesSpreads: model.usesSpreads, offset: model.settings.offsetSpreads,
            wide: model.widePages, style: model.style, failures: model.failures, direction: model.direction))
    }
}

final class PagedReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    struct State: Equatable {
        var target: ReaderModel.Target?
        var segments: [String]
        var usesSpreads: Bool
        var offset: Bool
        var wide: [String: Set<Int>]
        var style: ImageStyle
        var failures: [String: String]
        var direction: ReadingDirection
    }

    private let model: ReaderModel
    private let pager: UIPageViewController
    private var state: State?
    private var isMoving = false
    private var needsRefresh = false
    var onTap: (TapAction) -> Void = { _ in }
    var onSwipe: () -> Void = {}
    private(set) var closing: CloseGesture?

    init(model: ReaderModel, isVertical: Bool) {
        self.model = model
        pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: isVertical ? .vertical : .horizontal,
                                     options: [.interPageSpacing: 16])
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        pager.dataSource = self
        pager.delegate = self
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.view)
        pager.didMove(toParent: self)

        let double = DoubleTapGesture(target: self, action: #selector(doubleTapped))
        double.name = "double"
        double.delegate = self
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        single.delegate = self
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(single)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.45
        hold.delegate = self
        view.addGestureRecognizer(hold)
        closing = CloseGesture(on: view, style: pager.navigationOrientation == .vertical ? .sideways : .edgeOrDown) { [weak self] in
            guard let self else { return false }
            return model.app.preferences.swipeToClose && visible?.isZoomed != true && !isMoving
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    private var isReversed: Bool { model.direction == .rightToLeft }
    private var visible: PageItemController? { pager.viewControllers?.first as? PageItemController }

    // MARK: Content

    func refresh(_ new: State) {
        guard new != state else { return }
        let old = state
        state = new
        guard !new.segments.isEmpty else { return }
        // Changing pages in the middle of a swipe would break it, so wait for it to finish.
        guard !isMoving else { needsRefresh = true; return }
        if new.target != old?.target || visible == nil {
            guard let target = new.target, let item = model.item(for: target.page, in: target.chapterID) else { return }
            if visible?.item != item || new.style != old?.style { set(item) }
        } else if let visible {
            switch visible.item {
            case .pages(let id, let pages):
                // Keep the first visible page in view when the grouping changes.
                guard let first = pages.first, let item = model.item(for: first, in: id) else { return }
                if item != visible.item || new.style != old?.style { set(item) } else { reloadNeighbors() }
            case .boundary:
                visible.update()
                reloadNeighbors()
            }
        }
    }

    private func controller(_ item: ReaderItem) -> PageItemController {
        let page = PageItemController(item: item, model: model, isReversed: isReversed)
        // A zoomed page moves under the finger, so reaching its edge mustn't turn it.
        page.onZoom = { [weak self, weak page] in
            guard let self, page === visible else { return }
            allowSwiping()
        }
        return page
    }

    private func set(_ item: ReaderItem) {
        pager.setViewControllers([controller(item)], direction: .forward, animated: false)
        allowSwiping()
        model.show(item)
    }

    private func allowSwiping() {
        for case let scroll as UIScrollView in pager.view.subviews { scroll.isScrollEnabled = visible?.isZoomed != true }
    }

    /// The pager remembers neighbors, including missing ones. Setting the same page again makes it ask again.
    private func reloadNeighbors() {
        guard let visible else { return }
        pager.setViewControllers([visible], direction: .forward, animated: false)
    }

    private func neighbor(_ controller: UIViewController, forward: Bool) -> UIViewController? {
        guard let item = (controller as? PageItemController)?.item else { return nil }
        return (forward ? model.item(after: item) : model.item(before: item)).map(self.controller)
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? {
        neighbor(controller, forward: isReversed)
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? {
        neighbor(controller, forward: !isReversed)
    }

    func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        isMoving = true
        onSwipe()
    }

    func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController],
                            transitionCompleted completed: Bool) {
        (previousViewControllers.first as? PageItemController)?.resetZoom()
        finishedMoving()
    }

    private func finishedMoving() {
        isMoving = false
        allowSwiping()
        if let item = visible?.item { model.show(item) }
        if needsRefresh, var latest = state {
            needsRefresh = false
            // Forget what may have been missed, then apply it.
            let target = latest.target
            latest.segments = []
            state = latest
            let current = State(target: target, segments: model.segments.map(\.chapter.id), usesSpreads: model.usesSpreads,
                                offset: model.settings.offsetSpreads, wide: model.widePages, style: model.style, failures: model.failures,
                                direction: model.direction)
            refresh(current)
        }
    }

    func turn(forward: Bool) {
        guard !isMoving, let item = visible?.item else { return }
        guard let next = forward ? model.item(after: item) : model.item(before: item) else { return }
        let animated = model.app.preferences.animatesTurns && !UIAccessibility.isReduceMotionEnabled
        isMoving = true
        pager.setViewControllers([controller(next)], direction: forward != isReversed ? .forward : .reverse, animated: animated) { [weak self] _ in
            // Wait a moment, because the pager still uses the old page right after the animation.
            DispatchQueue.main.async { self?.finishedMoving() }
        }
    }

    // MARK: Input

    private func action(at point: CGPoint) -> TapAction {
        let preferences = model.app.preferences
        return preferences.tapZones.action(x: point.x / max(1, view.bounds.width), y: point.y / max(1, view.bounds.height),
                                           direction: model.direction, swapped: preferences.swapTapZones)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let action = visible?.isZoomed == true ? .menu : action(at: gesture.location(in: view))
        switch action {
        case .next: turn(forward: true)
        case .previous: turn(forward: false)
        case .menu: break
        }
        onTap(action)
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, !isMoving, let visible, case .pages(let id, _) = visible.item, let spot = visible.page(at: gesture) else { return }
        model.app.haptic(.medium)
        model.chosenPage = .init(chapterID: id, page: spot.page, y: spot.y)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard !isMoving else { return }
        visible?.toggleZoom(at: gesture)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        // Chapter cards can't zoom, so taps there don't wait for a second one.
        return gesture.name != "double" || visible?.canZoom == true
    }

    override var canBecomeFirstResponder: Bool { true }

    /// Listening for a keyboard's keys must never bring up the one on screen, which iOS otherwise does after a sheet closes.
    private let noKeyboard = UIView()
    override var inputView: UIView? { noKeyboard }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, " "].map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(keyPressed))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func keyPressed(_ command: UIKeyCommand) {
        switch command.input {
        case UIKeyCommand.inputLeftArrow: turn(forward: isReversed)
        case UIKeyCommand.inputRightArrow: turn(forward: !isReversed)
        case UIKeyCommand.inputUpArrow: turn(forward: false)
        default: turn(forward: true)
        }
    }
}

/// One screen of the paged reader: one or two pages that can be zoomed, or a chapter card.
final class PageItemController: UIViewController, UIScrollViewDelegate {
    let item: ReaderItem
    private let model: ReaderModel
    private let isReversed: Bool
    private let scroll = UIScrollView()
    private let content = UIView()
    private var pages: [PageImageView] = []
    private var boundary: BoundaryView?
    private var lastSize = CGSize.zero
    var onZoom: () -> Void = {}

    init(item: ReaderItem, model: ReaderModel, isReversed: Bool) {
        self.item = item
        self.model = model
        self.isReversed = isReversed
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch item {
        case .boundary:
            let card = BoundaryView(frame: view.bounds)
            card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(card)
            boundary = card
            update()
        case .pages(let id, let indices):
            scroll.delegate = self
            scroll.maximumZoomScale = 5
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.frame = view.bounds
            scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scroll)
            scroll.addSubview(content)
            guard let segment = model.segment(id) else { return }
            for index in indices where segment.pages.indices.contains(index) {
                let page = PageImageView()
                page.onImage = { [weak self] image in
                    if image.size.width > image.size.height * 1.1 { self?.model.noteWide(index, in: id) }
                    self?.arrange()
                }
                content.addSubview(page)
                pages.append(page)
                page.load(segment.pages[index], model: model)
            }
        }
    }

    func update() { if case .boundary(let id) = item { boundary?.update(after: id, model: model) } }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != lastSize else { return }
        lastSize = view.bounds.size
        scroll.zoomScale = 1
        arrange()
    }

    private func arrange() {
        guard !pages.isEmpty, scroll.zoomScale == 1 else { return }
        content.frame = CGRect(origin: .zero, size: scroll.bounds.size)
        scroll.contentSize = content.frame.size
        guard pages.count == 2 else { pages[0].frame = content.bounds; return }
        // Put the two pages edge to edge, so artwork that crosses the fold lines up.
        let ordered = isReversed ? pages.reversed() : pages
        let ratios = ordered.map { page in page.imageView.image.map { $0.size.width / $0.size.height } ?? 0.7 }
        let height = min(content.bounds.height, content.bounds.width / (ratios[0] + ratios[1]))
        var x = (content.bounds.width - height * (ratios[0] + ratios[1])) / 2
        for (page, ratio) in zip(ordered, ratios) {
            page.frame = CGRect(x: x, y: (content.bounds.height - height) / 2, width: height * ratio, height: height)
            x += height * ratio
        }
    }

    /// The page under a finger, and how far down it the finger is.
    func page(at gesture: UIGestureRecognizer) -> (page: Int, y: Double)? {
        guard case .pages(_, let indices) = item, pages.count == indices.count else { return nil }
        let x = gesture.location(in: content).x
        guard let found = pages.indices.min(by: { abs(pages[$0].frame.midX - x) < abs(pages[$1].frame.midX - x) }) else { return nil }
        let height = max(1, pages[found].bounds.height)
        return (indices[found], min(1, max(0, gesture.location(in: pages[found]).y / height)))
    }

    // MARK: Zoom

    var canZoom: Bool { !pages.isEmpty }
    var isZoomed: Bool { scroll.zoomScale > 1.01 }

    func resetZoom() { scroll.setZoomScale(1, animated: false) }

    func toggleZoom(at gesture: UIGestureRecognizer) {
        guard !pages.isEmpty else { return }
        if isZoomed { scroll.setZoomScale(1, animated: true); return }
        let point = gesture.location(in: content)
        let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
        scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { onZoom() }
}
