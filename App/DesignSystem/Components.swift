import LibraryKit
import SourceKit
import SwiftUI

enum Metrics {
    static let coverRatio: CGFloat = 2 / 3
}

/// Loads and shows a cover, keeping its shape while it loads.
struct CoverView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    let cover: ImageRef?
    let source: SourceID
    var width: CGFloat = 180
    /// Nil uses the setting.
    var cornerRadius: CGFloat?
    var onLoad: ((UIImage) -> Void)?

    @State private var image: UIImage?
    @State private var failed = false

    private var style: ImageStyle {
        // A few fixed sizes, so the same cover isn't prepared again for every layout.
        ImageStyle(maxWidth: [200, 400, 700].first { CGFloat($0) >= width * scale * 0.85 } ?? 1000)
    }

    var body: some View {
        let cornerRadius = cornerRadius ?? CGFloat(app.preferences.coverCorners)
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
    @Environment(AppModel.self) private var app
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
                            .clipShape(.rect(cornerRadius: app.preferences.coverCorners, style: .continuous))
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
                Text(title).font(app.preferences.titleSize.font).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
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
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    var isCompact = false
    @ViewBuilder let content: Content

    var body: some View {
        let base: CGFloat = sizeClass == .regular ? 150 : 104
        let minimum = typeSize.isAccessibilitySize ? base * 1.45 : isCompact ? base * 0.85 : base
        let chosen = app.preferences.coverColumns
        let columns = chosen > 0 && !typeSize.isAccessibilitySize ? Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: chosen)
            : [GridItem(.adaptive(minimum: minimum), spacing: 14, alignment: .top)]
        LazyVGrid(columns: columns, spacing: 18) { content }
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

/// A settings page. The black theme gets darker groups than the system's.
struct ThemedForm<Content: View>: View {
    @Environment(AppModel.self) private var app
    @ViewBuilder let content: Content

    var body: some View {
        Form { Group { content }.listRowBackground(app.preferences.theme == .black ? Color(uiColor: UIColor(hex: 0x131315)) : nil) }
            .themedBackground()
    }
}

/// A search field that a toolbar button shows and hides.
struct SearchField: View {
    @FocusState private var isFocused: Bool
    @Binding var text: String
    @Binding var isShown: Bool
    let prompt: String
    var submit: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt, text: $text).focused($isFocused).submitLabel(.search).onSubmit(submit).autocorrectionDisabled()
                if !text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 44).background(.fill.tertiary, in: .capsule)
            Button("Cancel") { text = ""; isShown = false }
        }
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 6)
        .onAppear { isFocused = true }
    }
}

/// An icon at the end of a row, large enough to tap comfortably.
struct RowButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).font(.title3)
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: 44, height: 44).contentShape(.rect).buttonStyle(.plain)
    }
}

struct ProgressRing: View {
    let value: Double

    var body: some View {
        ZStack {
            Circle().stroke(.fill, lineWidth: 2.5)
            Circle().trim(from: 0, to: min(1, max(0.04, value))).stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13).accessibilityHidden(true)
    }
}

/// Heading above a group of rows.
struct RowHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.headline.weight(.regular)).foregroundStyle(.primary).textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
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
    /// Large title on the same line as the buttons.
    func mainHeader(_ title: String) -> some View { navigationTitle(title).toolbarTitleDisplayMode(.inlineLarge) }

    @ViewBuilder
    func searchField(_ text: Binding<String>, isShown: Binding<Bool>, prompt: String, submit: @escaping () -> Void = {}) -> some View {
        safeAreaBar(edge: .top) { if isShown.wrappedValue { SearchField(text: text, isShown: isShown, prompt: prompt, submit: submit) } }
    }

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
    /// A page to go back to, including when rereading.
    var hasPlace: Bool { lastPage > 0 }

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
    var color: Color {
        switch self {
        case .mangaDex: Color(red: 0.86, green: 0.36, blue: 0.2)
        case .suwayomi: Color(red: 0.35, green: 0.4, blue: 0.85)
        case .komga: Color(red: 0.1, green: 0.42, blue: 0.8)
        case .kavita: Color(red: 0.18, green: 0.5, blue: 0.36)
        case .files: Color(red: 0.55, green: 0.38, blue: 0.24)
        }
    }

    var name: String {
        switch self {
        case .mangaDex: "MangaDex"
        case .suwayomi: "Suwayomi"
        case .komga: "Komga"
        case .kavita: "Kavita"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .mangaDex: "globe.asia.australia.fill"
        case .suwayomi: "puzzlepiece.extension.fill"
        case .komga: "externaldrive.fill.badge.wifi"
        case .kavita: "building.columns.fill"
        case .files: "folder.fill"
        }
    }
}
