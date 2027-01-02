import SourceKit
import SwiftUI
import UIKit

/// One continuous strip, for webtoons and long-strip comics.
struct WebtoonReader: UIViewControllerRepresentable {
    let model: ReaderModel
    let onTap: (TapAction) -> Void
    let onSwipe: () -> Void
    let onClose: (CloseGesture.Event) -> Void

    func makeUIViewController(context: Context) -> WebtoonController { WebtoonController(model: model) }

    func updateUIViewController(_ controller: WebtoonController, context: Context) {
        controller.loadViewIfNeeded()
        controller.onTap = onTap
        controller.onSwipe = onSwipe
        controller.closing?.onEvent = onClose
        controller.setAutoScroll(model.isAutoScrolling)
        controller.refresh(target: model.target, segments: model.segments.map(\.chapter.id), style: model.style,
                           margin: model.settings.webtoonMargin, failures: model.failures)
    }
}

/// Stacks items in a column that can be scaled up, for zooming.
final class StripLayout: UICollectionViewLayout {
    /// Height divided by width for each item.
    var ratios: [CGFloat] = []
    /// Items with a fixed height instead, such as chapter cards.
    var fixedHeights: [Int: CGFloat] = [:]
    var scale: CGFloat = 1
    var margin: CGFloat = 0
    private var offsets: [CGFloat] = [0]

    private var viewWidth: CGFloat { collectionView?.bounds.width ?? 0 }
    var itemWidth: CGFloat { max(1, viewWidth * (1 - margin * 2) * scale) }
    private var contentWidth: CGFloat { max(viewWidth, itemWidth) }

    override func prepare() {
        super.prepare()
        measure()
    }

    /// Works out every position. Also called directly, to know where things will be before they're drawn.
    func measure() {
        offsets = [0]
        offsets.reserveCapacity(ratios.count + 1)
        for (index, ratio) in ratios.enumerated() { offsets.append(offsets[index] + (fixedHeights[index] ?? (ratio * itemWidth).rounded())) }
    }

    override var collectionViewContentSize: CGSize { CGSize(width: contentWidth, height: offsets.last ?? 0) }

    func frame(_ index: Int) -> CGRect {
        guard index + 1 < offsets.count else { return .zero }
        return CGRect(x: (contentWidth - itemWidth) / 2, y: offsets[index], width: itemWidth, height: offsets[index + 1] - offsets[index])
    }

    /// The item at a height, found by binary search.
    func index(at y: CGFloat) -> Int {
        var (low, high) = (0, max(0, ratios.count - 1))
        while low < high {
            let middle = (low + high + 1) / 2
            if offsets.count > middle, offsets[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = frame(path.item)
        return attributes
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !ratios.isEmpty, rect.maxY >= 0 else { return [] }
        return (index(at: rect.minY)...index(at: rect.maxY)).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func shouldInvalidateLayout(forBoundsChange new: CGRect) -> Bool { new.width != collectionView?.bounds.width }
}

final class WebtoonController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching,
    UIGestureRecognizerDelegate {
    private let model: ReaderModel
    private let layout = StripLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var items: [ReaderItem] = []
    private var ratios: [ReaderItem: CGFloat] = [:]
    private var target: ReaderModel.Target?
    private var pendingTarget: ReaderModel.Target?
    private var style: ImageStyle?
    private var lastReport: ReaderItem?
    private var lastWidth: CGFloat = 0
    private var pinchStart: (scale: CGFloat, spot: Spot?) = (1, nil)
    /// Shapes learned since the last layout.
    private var newRatios: [ReaderItem: CGFloat] = [:]
    /// True while the strip is being resized, when its position means nothing yet.
    private var isResizing = false
    private var isMovingUp = false
    private var lastY: CGFloat = 0
    var onTap: (TapAction) -> Void = { _ in }
    var onSwipe: () -> Void = {}
    private(set) var closing: CloseGesture?
    private var autoScroll: CADisplayLink?
    private var autoScrollRemainder: CGFloat = 0

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.showsVerticalScrollIndicator = false
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.register(StripCell.self, forCellWithReuseIdentifier: "page")
        collection.register(BoundaryCell.self, forCellWithReuseIdentifier: "boundary")
        view.addSubview(collection)

        // Two fingers zoom, and would otherwise also scroll against the zooming.
        collection.panGestureRecognizer.maximumNumberOfTouches = 1
        let double = DoubleTapGesture(target: self, action: #selector(doubleTapped))
        double.delegate = self
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        single.delegate = self
        for gesture in [double, single, UIPinchGestureRecognizer(target: self, action: #selector(pinched))] { view.addGestureRecognizer(gesture) }
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.45
        hold.delegate = self
        view.addGestureRecognizer(hold)
        closing = CloseGesture(on: view, style: .sideways) { [weak self] in
            guard let self else { return false }
            return model.app.preferences.swipeToClose && layout.scale <= 1.01
        }
    }

    // MARK: Hands-free scrolling

    func setAutoScroll(_ on: Bool) {
        guard on != (autoScroll != nil) else { return }
        autoScroll?.invalidate()
        autoScroll = nil
        guard on else { return }
        // The link keeps its target alive, so it points at a small helper instead of this controller.
        let link = CADisplayLink(target: LinkTarget { [weak self] in self?.autoScrollStep($0) }, selector: #selector(LinkTarget.fire))
        link.add(to: .main, forMode: .common)
        autoScroll = link
    }

    private func autoScrollStep(_ link: CADisplayLink) {
        guard !collection.isTracking, !collection.isDecelerating, !items.isEmpty else { return }
        autoScrollRemainder += min(0.05, link.targetTimestamp - link.timestamp) * model.app.preferences.autoScrollSpeed
        // Whole pixels only, or slow speeds would round down to nothing.
        let pixel = 1 / max(1, traitCollection.displayScale), step = (autoScrollRemainder / pixel).rounded(.down) * pixel
        guard step > 0 else { return }
        autoScrollRemainder -= step
        let old = collection.contentOffset.y
        setOffset(old + step)
        report()
        if collection.contentOffset.y <= old { model.isAutoScrolling = false }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.isAutoScrolling = false
        setAutoScroll(false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = view.bounds.width
        guard width > 0, width != lastWidth else { return }
        // Keep the same spot on screen when the device turns.
        let anchor = lastWidth > 0 ? currentAnchor() : nil
        lastWidth = width
        collection.frame = view.bounds
        updateLayout()
        if let pendingTarget { scroll(to: pendingTarget) } else if let anchor { restore(anchor) }
    }

    // MARK: Content

    func refresh(target: ReaderModel.Target?, segments: [String], style: ImageStyle, margin: Double, failures: [String: String]) {
        let anchor = currentAnchor()
        let new = model.segments.flatMap { segment in
            segment.pages.indices.map { ReaderItem.pages(chapterID: segment.chapter.id, [$0]) } + [.boundary(after: segment.chapter.id)]
        }
        let marginChanged = layout.margin != margin
        layout.margin = margin
        if new != items || style != self.style {
            if style.cropsBorders != self.style?.cropsBorders { ratios = [:] }
            self.style = style
            items = new
            updateLayout()
            collection.reloadData()
            collection.layoutIfNeeded()
            if let anchor { restore(anchor) }
        } else {
            if marginChanged {
                updateLayout()
                if let anchor { restore(anchor) }
            }
            for case let cell as BoundaryCell in collection.visibleCells { cell.update(model: model) }
        }
        if target != self.target, let target {
            self.target = target
            if lastWidth > 0, !items.isEmpty { scroll(to: target) } else { pendingTarget = target }
        } else if pendingTarget != nil, lastWidth > 0, !items.isEmpty { scroll(to: pendingTarget!) }
    }

    private func updateLayout() {
        layout.ratios = items.map { ratios[$0] ?? 1.45 }
        layout.fixedHeights = [:]
        for (index, item) in items.enumerated() {
            if case .boundary = item { layout.fixedHeights[index] = max(320, view.bounds.height * 0.55) }
        }
        layout.invalidateLayout()
    }

    private func scroll(to target: ReaderModel.Target) {
        guard let index = items.firstIndex(of: .pages(chapterID: target.chapterID, [target.page])) else { return }
        pendingTarget = nil
        collection.layoutIfNeeded()
        setOffset(layout.frame(index).minY)
        lastReport = nil
        report()
    }

    private func setOffset(_ y: CGFloat) {
        let limit = max(0, layout.collectionViewContentSize.height - collection.bounds.height)
        collection.contentOffset.y = min(max(0, y), limit)
    }

    /// The item at the top of the screen, and how far down it the screen starts.
    private func currentAnchor() -> (item: ReaderItem, fraction: CGFloat)? {
        guard !items.isEmpty, lastWidth > 0 else { return nil }
        let y = collection.contentOffset.y, index = layout.index(at: y), frame = layout.frame(index)
        guard items.indices.contains(index), frame.height > 0 else { return nil }
        return (items[index], (y - frame.minY) / frame.height)
    }

    private func restore(_ anchor: (item: ReaderItem, fraction: CGFloat)) {
        guard let index = items.firstIndex(of: anchor.item) else { return }
        collection.layoutIfNeeded()
        let frame = layout.frame(index)
        setOffset(frame.minY + frame.height * anchor.fraction)
    }

    private func learn(_ ratio: CGFloat, for item: ReaderItem) {
        guard abs((newRatios[item] ?? ratios[item] ?? 0) - ratio) > 0.001 else { return }
        if newRatios.isEmpty { DispatchQueue.main.async { [weak self] in self?.applyRatios() } }
        newRatios[item] = ratio
    }

    /// Uses the images' real shapes, all at once, without moving what's being read.
    private func applyRatios() {
        let top = collection.contentOffset.y
        var shift: CGFloat = 0
        for (item, ratio) in newRatios {
            ratios[item] = ratio
            guard let index = items.firstIndex(of: item), layout.ratios.indices.contains(index) else { continue }
            let old = layout.frame(index)
            layout.ratios[index] = ratio
            // When scrolling back up, a page comes in from its end, so its end stays put.
            if old.maxY <= top + 1 || (isMovingUp && old.minY < top - 1) { shift += (ratio * layout.itemWidth).rounded() - old.height }
        }
        newRatios = [:]
        layout.measure()
        let context = UICollectionViewLayoutInvalidationContext()
        // Adjusting through the context keeps a fling going.
        context.contentOffsetAdjustment.y = shift
        isResizing = true
        layout.invalidateLayout(with: context)
        collection.layoutIfNeeded()
        isResizing = false
        lastY = collection.contentOffset.y
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let item = items[path.item]
        switch item {
        case .boundary(let id):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "boundary", for: path) as! BoundaryCell
            cell.chapterID = id
            cell.update(model: model)
            return cell
        case .pages(let id, let pages):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: path) as! StripCell
            if let ref = model.segment(id)?.pages[pages[0]] {
                cell.page.onImage = { [weak self] image in
                    // Outside the cell request, because it changes the layout.
                    let ratio = image.size.height / max(1, image.size.width)
                    self?.learn(ratio, for: item)
                }
                cell.page.load(ref, model: model)
            }
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        for path in paths where items.indices.contains(path.item) {
            guard case .pages(let id, let pages) = items[path.item], let ref = model.segment(id)?.pages[pages[0]] else { continue }
            Task { _ = try? await model.image(ref) }
        }
    }

    // MARK: Position

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { onSwipe() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isResizing else { return }
        if scrollView.contentOffset.y != lastY { isMovingUp = scrollView.contentOffset.y < lastY }
        lastY = scrollView.contentOffset.y
        if scrollView.isTracking || scrollView.isDecelerating { report() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { report() }

    private func report() {
        guard !items.isEmpty else { return }
        let bottom = collection.contentOffset.y + collection.bounds.height
        let index = layout.index(at: collection.contentOffset.y + collection.bounds.height * 0.4)
        let item = items[index]
        // The end counts once the last page has been scrolled into view completely.
        if case .pages(let id, let pages) = item, let count = model.segment(id)?.pages.count, pages[0] >= count - 2,
           let last = items.firstIndex(of: .pages(chapterID: id, [count - 1])), layout.frame(last).maxY <= bottom + 2 {
            let end = ReaderItem.boundary(after: id)
            if lastReport != end {
                lastReport = end
                model.show(chapterID: id, pages: [count - 1], reachedEnd: true)
            }
            return
        }
        guard item != lastReport else { return }
        lastReport = item
        switch item {
        case .pages(let id, let pages): model.show(chapterID: id, pages: pages)
        case .boundary(let id):
            if let count = model.segment(id)?.pages.count { model.show(chapterID: id, pages: [count - 1], reachedEnd: true) }
            model.show(item)
        }
    }

    // MARK: Input

    private func action(at point: CGPoint) -> TapAction {
        let preferences = model.app.preferences
        return preferences.tapZones.action(x: point.x / max(1, view.bounds.width), y: point.y / max(1, view.bounds.height),
                                           direction: .webtoon, swapped: preferences.swapTapZones)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let action = layout.scale > 1.01 ? .menu : action(at: gesture.location(in: view))
        switch action {
        case .next: step(0.8)
        case .previous: step(-0.8)
        case .menu: break
        }
        onTap(action)
    }

    private func step(_ screens: CGFloat) {
        let limit = max(0, layout.collectionViewContentSize.height - collection.bounds.height)
        let y = min(max(0, collection.contentOffset.y + collection.bounds.height * screens), limit)
        let animated = model.app.preferences.animatesTurns && !UIAccessibility.isReduceMotionEnabled
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: y), animated: animated)
        if !animated { report() }
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        guard let spot = spot(at: point) else { return }
        zoom(to: layout.scale > 1.01 ? 1 : 2.2, keeping: spot, at: point)
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let spot = spot(at: gesture.location(in: view)), case .pages(let id, let pages) = spot.item else { return }
        model.app.haptic(.medium)
        model.isAutoScrolling = false
        model.chosenPage = .init(chapterID: id, page: pages[0], y: min(1, max(0, spot.y)))
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began: pinchStart = (layout.scale, spot(at: point))
        case .changed:
            // With one finger left, the middle of the pinch would jump to it.
            guard let spot = pinchStart.spot, gesture.numberOfTouches > 1 else { return }
            zoom(to: min(4, max(1, pinchStart.scale * gesture.scale)), keeping: spot, at: point)
        default:
            if layout.scale < 1.05, layout.scale != 1, let spot = spot(at: point) { zoom(to: 1, keeping: spot, at: point) }
        }
    }

    /// A place on a page, as fractions of its size, so it survives any change of scale.
    private struct Spot { let item: ReaderItem; let x: CGFloat; let y: CGFloat }

    private func spot(at point: CGPoint) -> Spot? {
        let x = collection.contentOffset.x + point.x, y = collection.contentOffset.y + point.y
        let index = layout.index(at: y), frame = layout.frame(index)
        guard items.indices.contains(index), frame.width > 0, frame.height > 0 else { return nil }
        return Spot(item: items[index], x: (x - frame.minX) / frame.width, y: (y - frame.minY) / frame.height)
    }

    /// Scales the strip and puts a spot on it at a point on screen.
    private func zoom(to scale: CGFloat, keeping spot: Spot, at point: CGPoint) {
        guard let index = items.firstIndex(of: spot.item) else { return }
        // Scrolling that hasn't finished would carry on toward its old position, which is a different page at the new scale.
        if collection.isTracking || collection.isDragging {
            collection.panGestureRecognizer.isEnabled = false
            collection.panGestureRecognizer.isEnabled = true
        }
        collection.setContentOffset(collection.contentOffset, animated: false)
        isResizing = true
        layout.scale = scale
        layout.measure()
        let frame = layout.frame(index), size = layout.collectionViewContentSize
        let offset = CGPoint(
            x: min(max(0, frame.minX + frame.width * spot.x - point.x), max(0, size.width - collection.bounds.width)),
            y: min(max(0, frame.minY + frame.height * spot.y - point.y), max(0, size.height - collection.bounds.height)))
        layout.invalidateLayout()
        // Moved before the layout, so pages at the old position are never loaded.
        collection.setContentOffset(offset, animated: false)
        collection.layoutIfNeeded()
        // The new size may have limited the move the first time.
        if abs(collection.contentOffset.y - offset.y) > 1 || abs(collection.contentOffset.x - offset.x) > 1 {
            collection.setContentOffset(offset, animated: false)
            collection.layoutIfNeeded()
        }
        isResizing = false
        lastY = collection.contentOffset.y
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        return true
    }

    override var canBecomeFirstResponder: Bool { true }

    /// Listening for a keyboard's keys must never bring up the one on screen, which iOS otherwise does after a sheet closes.
    private let noKeyboard = UIView()
    override var inputView: UIView? { noKeyboard }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, " "].map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(keyPressed))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func keyPressed(_ command: UIKeyCommand) {
        step([UIKeyCommand.inputUpArrow, UIKeyCommand.inputLeftArrow].contains(command.input) ? -0.8 : 0.8)
    }
}

@MainActor
private final class LinkTarget: NSObject {
    private let action: (CADisplayLink) -> Void
    init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func fire(_ link: CADisplayLink) { action(link) }
}

private final class StripCell: UICollectionViewCell {
    let page = PageImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        page.frame = contentView.bounds
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        page.imageView.contentMode = .scaleToFill // The cell takes the image's shape, so nothing is stretched.
        contentView.addSubview(page)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        page.onImage = nil
        page.cancel()
    }
}

private final class BoundaryCell: UICollectionViewCell {
    private let card = BoundaryView()
    var chapterID = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.frame = contentView.bounds
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(card)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(model: ReaderModel) { card.update(after: chapterID, model: model) }
}
