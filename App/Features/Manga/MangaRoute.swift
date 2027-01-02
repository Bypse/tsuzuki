import LibraryKit
import SourceKit
import SwiftUI

struct MangaRoute: Hashable {
    let id: String
    let title: String
    let cover: ImageRef?
    let source: SourceID

    init(_ manga: Manga) {
        id = manga.id
        title = manga.title
        cover = manga.cover
        source = manga.source
    }

    init(_ summary: MangaSummary, source: SourceID) {
        id = ItemKey(source: source, remoteID: summary.id).description
        title = summary.title
        cover = summary.cover
        self.source = source
    }
}

/// Screens without content of their own to identify them.
enum Page: Hashable { case upcoming, mangaDex, servers }

/// A navigation stack that can open manga. Pages slide in, so swiping right from anywhere goes back.
struct MangaStack<Content: View>: View {
    @State private var path = NavigationPath()
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationDestination(for: MangaRoute.self) { MangaScreen(route: $0) }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .upcoming: UpcomingScreen()
                    case .mangaDex: MangaDexScreen()
                    case .servers: ServersScreen()
                    }
                }
                .navigationDestination(for: BookmarksRoute.self) { BookmarksScreen(manga: $0.manga) }
                .navigationDestination(for: MigrationRoute.self) { MigrationScreen(old: $0.manga) }
        }
        .environment(\.navigate, Navigate(open: { path.append($0) }, back: { if !path.isEmpty { path.removeLast(min($0, path.count)) } }))
    }
}

/// Moves around the current stack from code.
struct Navigate {
    let open: @MainActor (any Hashable) -> Void
    let back: @MainActor (Int) -> Void

    init(open: @escaping @MainActor (any Hashable) -> Void, back: @escaping @MainActor (Int) -> Void) {
        self.open = open
        self.back = back
    }
}

extension EnvironmentValues { @Entry var navigate = Navigate(open: { _ in }, back: { _ in }) }

struct MangaLink<Label: View>: View {
    let route: MangaRoute
    @ViewBuilder let label: Label
    var body: some View { NavigationLink(value: route) { label }.buttonStyle(.plain) }
}
