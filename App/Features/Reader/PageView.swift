import SourceKit
import UIKit

/// Shows one page image, with a spinner while it loads and a retry button if it can't.
@MainActor
final class PageImageView: UIView {
    let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(configuration: .gray())
    private var task: Task<Void, Never>?
    private(set) var ref: ImageRef?
    var onImage: ((UIImage) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        spinner.color = .secondaryLabel
        spinner.hidesWhenStopped = true
        retry.configuration?.title = "Try Again"
        retry.configuration?.subtitle = "This page didn't load."
        retry.configuration?.image = UIImage(systemName: "arrow.clockwise")
        retry.configuration?.imagePadding = 8
        retry.isHidden = true
        for view in [imageView, spinner, retry] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        retry.sizeToFit()
        retry.center = spinner.center
    }

    func load(_ ref: ImageRef, model: ReaderModel) {
        cancel()
        self.ref = ref
        accessibilityLabel = "Page \((ref.index ?? 0) + 1)"
        if let image = model.app.images.cached(ref, style: model.style) { return show(image) }
        imageView.image = nil
        retry.isHidden = true
        isAccessibilityElement = true
        spinner.startAnimating()
        task = Task { [weak self] in
            do {
                let image = try await model.image(ref)
                guard !Task.isCancelled else { return }
                self?.show(image)
            } catch {
                guard !Task.isCancelled, !error.isCancellation, let self else { return }
                spinner.stopAnimating()
                retry.isHidden = false
                isAccessibilityElement = false
                retry.removeTarget(nil, action: nil, for: .allEvents)
                retry.addAction(UIAction(identifier: .init("retry")) { [weak self] _ in self?.load(ref, model: model) }, for: .touchUpInside)
            }
        }
    }

    private func show(_ image: UIImage) {
        spinner.stopAnimating()
        retry.isHidden = true
        isAccessibilityElement = true
        imageView.image = image
        onImage?(image)
    }

    func cancel() {
        task?.cancel()
        task = nil
        imageView.image = nil
        spinner.stopAnimating()
    }
}

/// The card between two chapters.
@MainActor
final class BoundaryView: UIView {
    private let label = UILabel()
    private let button = UIButton(configuration: .tinted())
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [label, spinner, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(after id: String, model: ReaderModel) {
        let finished = model.chapter(id), next = model.neighbor(of: id, forward: true)
        let light = model.app.preferences.readerBackground == .white
        let text = NSMutableAttributedString()
        func add(_ line: String, _ style: UIFont.TextStyle, _ alpha: CGFloat) {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            let color = (light ? UIColor.black : .white).withAlphaComponent(alpha)
            text.append(NSAttributedString(string: line, attributes: [.font: UIFont.preferredFont(forTextStyle: style), .foregroundColor: color]))
        }
        if let finished { add("End of \(finished.name)", .subheadline, 0.65) }
        spinner.color = light ? .darkGray : .lightGray
        spinner.stopAnimating()
        button.isHidden = true
        if let next {
            add("Next: \(next.name)", .title2, 1)
            if let subtitle = next.subtitle { add(subtitle, .body, 0.65) }
            // Warn about gaps, which usually mean a chapter hasn't been translated.
            if let a = finished?.number, let b = next.number, b - a > 1.01 {
                add("Some chapters in between aren't available.", .footnote, 0.65)
            }
            let missing = model.segment(next.id) == nil ? next.id : model.segment(id) == nil ? id : nil
            if let missing {
                if let failure = model.failures[missing] {
                    add(failure, .footnote, 0.65)
                    button.isHidden = false
                    button.configuration?.title = "Try Again"
                    button.removeTarget(nil, action: nil, for: .allEvents)
                    button.addAction(UIAction(identifier: .init("retry")) { _ in model.show(.boundary(after: id)) }, for: .touchUpInside)
                } else { spinner.startAnimating() }
            }
        } else {
            add("You're all caught up", .title2, 1)
            add("There's no newer chapter to read yet.", .body, 0.65)
        }
        label.attributedText = text
    }
}
