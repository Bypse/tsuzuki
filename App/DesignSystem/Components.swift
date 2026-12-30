import LibraryKit
import SourceKit
import SwiftUI

enum Metrics {
    static let cornerRadius: CGFloat = 12
    static let coverRatio: CGFloat = 2 / 3
}

/// Loads and shows a cover, keeping its shape while it loads.
struct CoverView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    let cover: ImageRef?
    let source: SourceID
    var width: CGFloat = 180
    var cornerRadius = Metrics.cornerRadius
    var onLoad: ((UIImage) -> Void)?

    @State private var image: UIImage?
    @State private var failed = false

    private var style: ImageStyle {
        // A few fixed sizes, so the same cover isn't prepared again for every layout.
        ImageStyle(maxWidth: [200, 400, 700].first { CGFloat($0) >= width * scale * 0.85 } ?? 1000)
    }

    var body: some View {
        let shown = image ?? cover.flatMap { app.images.cached($0, style: style) }
        Color.clear
            .aspectRatio(Metrics.coverRatio, contentMode: .fit)
            .overlay {
                if let shown {
                    Image(uiImage: shown).resizable().scaledToFill().transition(.opacity)
                } else {
                    Rectangle().fill(.fill.tertiary)
                        .overlay {
                            if failed || cover == nil { Image(systemName: "book.closed").font(.title2).foregroundStyle(.tertiary) }
                        }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
            .accessibilityHidden(true)
            .task(id: cover) { await load() }
    }

    private func load() async {
        guard let cover else { return }
        failed = false
        do {
            let loaded = try await app.images.image(cover, style: style, from: app.source(source))
            guard !Task.isCancelled else { return }
            withAnimation(image == nil ? .easeOut(duration: 0.2) : nil) { image = loaded }
            onLoad?(loaded)
        } catch { if !error.isCancellation { failed = true } }
    }
}

/// A cover with its title and optional badges, as used in grids.
struct CoverCell: View {
    let title: String
    let cover: ImageRef?
    let source: SourceID
    var width: CGFloat = 180
    var unread = 0
    var downloaded = 0
    var isCompact = false
    var isInLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            CoverView(cover: cover, source: source, width: width)
                .overlay(alignment: .bottomLeading) {
                    if isCompact {
                        Text(title).font(.caption.weight(.semibold)).lineLimit(2).foregroundStyle(.white)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background { LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).padding(.top, -24) }
                            .clipShape(.rect(cornerRadius: Metrics.cornerRadius, style: .continuous))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if downloaded > 0 { Badge(text: "\(downloaded)", symbol: "arrow.down", isProminent: false) }
                        if unread > 0 { Badge(text: "\(unread)") }
                        if isInLibrary { Badge(symbol: "bookmark.fill") }
                    }
                    .padding(6)
                }
                .shadow(color: .black.opacity(0.16), radius: 7, y: 4)
            if !isCompact {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }

    private var label: String {
        var parts = [title]
        if unread > 0 { parts.append("\(unread) unread") }
        if downloaded > 0 { parts.append("\(downloaded) downloaded") }
        if isInLibrary { parts.append("in library") }
        return parts.joined(separator: ", ")
    }
}

struct Badge: View {
    var text: String?
    var symbol: String?
    var isProminent = true

    var body: some View {
        HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            if let text { Text(text).monospacedDigit() }
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(isProminent ? AnyShapeStyle(.background) : AnyShapeStyle(.white))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(isProminent ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.65)), in: .capsule)
    }
}

/// Grid columns that suit the device and the chosen text size.
struct CoverGrid<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    var isCompact = false
    @ViewBuilder let content: Content

    var body: some View {
        let base: CGFloat = sizeClass == .regular ? 150 : 104
        let minimum = typeSize.isAccessibilitySize ? base * 1.45 : isCompact ? base * 0.85 : base
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 14, alignment: .top)], spacing: 18) { content }
            .padding(.horizontal, 16)
    }
}

struct ProblemView: View {
    let error: any Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load this", systemImage: "wifi.exclamationmark")
        } description: {
            Text(error.explanation)
        } actions: {
            Button("Try Again", action: retry).buttonStyle(.glassProminent)
        }
    }
}

/// Paints the background the chosen theme calls for.
private struct ThemedBackground: ViewModifier {
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        if app.preferences.theme == .black {
            content.scrollContentBackground(.hidden).background(Color.black.ignoresSafeArea())
        } else { content }
    }
}

/// Keeps a value in step with the database for as long as the view is shown.
private struct Observing<Value: Sendable, ID: Equatable>: ViewModifier {
    @Environment(AppModel.self) private var app
    let id: ID
    @Binding var value: Value
    let stream: @MainActor (LibraryStore) -> AsyncThrowingStream<Value, any Error>

    func body(content: Content) -> some View {
        content.task(id: id) {
            do { for try await new in stream(app.store) { value = new } } catch { app.show(error) }
        }
    }
}

extension LibraryStore {
    func stream<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T) -> AsyncThrowingStream<T, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in observe(fetch) { continuation.yield(value) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension View {
    func themedBackground() -> some View { modifier(ThemedBackground()) }

    func observing<Value: Sendable, ID: Equatable>(
        _ value: Binding<Value>, id: ID, _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> some View {
        modifier(Observing(id: id, value: value) { $0.stream(fetch) })
    }

    func observing<Value: Sendable>(_ value: Binding<Value>, _ fetch: @escaping @Sendable (Database) throws -> Value) -> some View {
        observing(value, id: 0, fetch)
    }
}

extension Chapter {
    /// "Chapter 12", or the title when there is no number.
    var name: String {
        guard let number else { return title.isEmpty ? "One-shot" : title }
        return "Chapter \(number.formatted(.number.grouping(.never).precision(.fractionLength(0...3))))"
    }

    /// The title, unless `name` already says it.
    var subtitle: String? {
        guard number != nil, !title.isEmpty, title.caseInsensitiveCompare(name) != .orderedSame else { return nil }
        return title
    }
}

extension PublicationStatus {
    var name: String? {
        switch self {
        case .ongoing: "Ongoing"
        case .completed: "Completed"
        case .hiatus: "On hiatus"
        case .cancelled: "Cancelled"
        case .unknown: nil
        }
    }
}

extension SourceKind {
    var name: String {
        switch self {
        case .mangaDex: "MangaDex"
        case .suwayomi: "Suwayomi"
        case .komga: "Komga"
        case .kavita: "Kavita"
        }
    }

    var symbol: String {
        switch self {
        case .mangaDex: "globe.asia.australia.fill"
        case .suwayomi: "puzzlepiece.extension.fill"
        case .komga: "externaldrive.fill.badge.wifi"
        case .kavita: "building.columns.fill"
        }
    }
}
