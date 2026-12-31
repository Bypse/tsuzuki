import LibraryKit
import SourceKit
import SwiftUI

struct MigrationRoute: Hashable { let manga: Manga }
struct MigrationList: Hashable { let source: SourceID }

/// Sources that manga in the library come from.
struct MigrationSources: View {
    @Environment(AppModel.self) private var app
    @State private var counts: [String: Int]?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Text("Move a manga to a different source and keep your place. Choose where it is now.").font(.subheadline).foregroundStyle(.secondary)
                .padding(.vertical, 6)
            if counts?.isEmpty == true {
                ContentUnavailableView("Your shelf is empty", systemImage: "books.vertical", description: Text("Manga in your library can be moved from here."))
            }
            ForEach((counts ?? [:]).keys.sorted { app.sourceName(.init(rawValue: $0)) < app.sourceName(.init(rawValue: $1)) }, id: \.self) { id in
                let source = app.source(SourceID(rawValue: id)), count = counts?[id] ?? 0
                NavigationLink(value: MigrationList(source: SourceID(rawValue: id))) {
                    HStack(spacing: 14) {
                        RemoteIcon(icon: source?.icon, source: source, symbol: source?.kind.symbol ?? "questionmark", color: source?.kind.color ?? .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.sourceName(SourceID(rawValue: id))).font(.body.weight(.medium))
                            Text("\(count) manga").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 58).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .observing($counts) { db in try LibraryStore.library(db).reduce(into: [:]) { $0[$1.manga.sourceID, default: 0] += 1 } }
    }
}

struct MigrationListScreen: View {
    @Environment(AppModel.self) private var app
    let sourceID: SourceID
    @State private var items: [ShelfItem]?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(items ?? []) { item in
                    NavigationLink(value: MigrationRoute(manga: item.manga)) {
                        HStack(spacing: 14) {
                            CoverView(cover: item.manga.cover, source: item.manga.source, width: FeedMetrics.coverWidth, cornerRadius: 8).frame(width: FeedMetrics.coverWidth)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.manga.title).font(.body.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                Text("\(item.total - item.unread) of \(item.total) chapters read").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .overlay { if items?.isEmpty == true { ContentUnavailableView("Nothing left here", systemImage: "checkmark.circle") } }
        .navigationTitle(app.sourceName(sourceID)).navigationBarTitleDisplayMode(.inline)
        .observing($items) { [sourceID] db in
            LibraryStore.sort(try LibraryStore.library(db).filter { $0.manga.source == sourceID }, by: .title, ascending: true)
        }
        .themedBackground()
    }
}

/// Finds the same manga elsewhere and moves everything about it across.
struct MigrationScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let old: Manga
    @State private var query = ""
    @State private var searched = ""
    @State private var checking: String?
    @State private var match: Match?

    private struct Match { let target: Manga; let preview: MigrationPreview }

    private var sources: [any MangaSource] {
        app.sources.filter { !app.preferences.hiddenLanguages.contains($0.language) || app.preferences.pinnedSources.contains($0.id.rawValue) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 14) {
                    CoverView(cover: old.cover, source: old.source, width: 80).frame(width: 80)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(old.title).font(.headline)
                        Text("Now on \(app.sourceName(old.source))").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                Text("Choose the same manga on another source.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
                if !searched.isEmpty {
                    ForEach(sources, id: \.id) { source in
                        SourceResults(source: source, query: searched, excluded: old.id, busy: checking) { check($0, source) }
                    }
                    .id(searched)
                }
            }
            .padding(.vertical, 12)
        }
        .searchable(text: $query, prompt: "Title to look for")
        .onSubmit(of: .search) { searched = query.trimmingCharacters(in: .whitespacesAndNewlines) }
        .onAppear { if searched.isEmpty { (query, searched) = (old.title, old.title) } }
        .disabled(checking != nil)
        .navigationTitle("Move Manga").navigationBarTitleDisplayMode(.inline)
        .alert("Move to \(match.map { app.sourceName($0.target.source) } ?? "this source")?",
               isPresented: Binding(get: { match != nil }, set: { if !$0 { match = nil } }), presenting: match) { match in
            Button("Cancel", role: .cancel) {}
            Button("Move") { move(to: match.target) }
        } message: { Text(Self.summary($0.preview)) }
        .themedBackground()
    }

    static func summary(_ preview: MigrationPreview) -> String {
        let read = preview.read == 0 ? "You haven't finished any chapters yet."
            : preview.read == 1 ? (preview.matchedRead == 1 ? "The chapter you've read was found." : "The chapter you've read wasn't found.")
            : preview.matchedRead == preview.read ? "All \(preview.read) chapters you've read were found."
            : "\(preview.matchedRead) of the \(preview.read) chapters you've read were found."
        return "It has \(preview.newChapters) chapters; the current one has \(preview.oldChapters). \(read)\n\n"
            + "Categories, bookmarks, tracking and reader settings move too. Saved downloads stay with the old version."
    }

    /// Loads the other version's chapters, to show what would carry over.
    private func check(_ summary: MangaSummary, _ source: any MangaSource) {
        guard checking == nil else { return }
        checking = ItemKey(source: source.id, remoteID: summary.id).description
        Task {
            defer { checking = nil }
            do {
                let target = try await app.store.remember(summary, from: source.id)
                try await app.refresh(target)
                let (old, new) = (old.id, target.id)
                let (before, after) = try await app.store.read { db in
                    (try LibraryStore.chapters(db, of: old).map(\.chapter), try LibraryStore.chapters(db, of: new).map(\.chapter))
                }
                guard !after.isEmpty else { app.show("That version has no chapters.", symbol: "exclamationmark.triangle.fill"); return }
                match = Match(target: target, preview: Migration.preview(from: before, to: after))
            } catch { app.show(error) }
        }
    }

    private func move(to target: Manga) {
        Task {
            do {
                let record = try await app.store.migrate(from: old.id, to: target.id, needsSync: app.source(target.source)?.syncsProgress ?? false)
                app.haptic(.medium)
                app.show("Moved to \(app.sourceName(target.source)).", symbol: "arrow.left.arrow.right") { [app] in
                    try await app.store.undo(record)
                    await app.syncProgress()
                }
                navigate.back(1)
                navigate.open(MangaRoute(target))
                await app.syncProgress()
            } catch { app.show(error) }
        }
    }
}
