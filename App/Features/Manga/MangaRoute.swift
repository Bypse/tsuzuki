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

/// A navigation stack that opens manga with the cover growing into place.
struct MangaStack<Content: View>: View {
    @Namespace private var covers
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .environment(\.coverSpace, covers)
                .navigationDestination(for: MangaRoute.self) { route in
                    MangaScreen(route: route).navigationTransition(.zoom(sourceID: route.id, in: covers))
                }
        }
    }
}

extension EnvironmentValues { @Entry var coverSpace: Namespace.ID? }

struct MangaLink<Label: View>: View {
    @Environment(\.coverSpace) private var covers
    @Environment(AppModel.self) private var app
    let route: MangaRoute
    var summary: MangaSummary?
    @ViewBuilder let label: Label

    var body: some View {
        let link = NavigationLink(value: route) { label }.buttonStyle(.plain)
        if let covers { link.matchedTransitionSource(id: route.id, in: covers) } else { link }
    }
}
