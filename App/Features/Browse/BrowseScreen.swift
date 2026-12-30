import LibraryKit
import SourceKit
import SwiftUI

struct BrowseScreen: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var searched = ""

    var body: some View {
        MangaStack {
            Group {
                if searched.isEmpty { sourceList } else { GlobalSearch(query: searched).id(searched) }
            }
            .navigationTitle("Browse")
            .searchable(text: $query, prompt: "Search every source")
            .onSubmit(of: .search) { searched = query.trimmingCharacters(in: .whitespacesAndNewlines) }
            .onChange(of: query) { if query.isEmpty { searched = "" } }
            .navigationDestination(for: SourceID.self) { SourceScreen(sourceID: $0) }
            .navigationDestination(for: Server.self) { ExtensionsScreen(server: $0) }
            .themedBackground()
        }
    }

    private var sourceList: some View {
        List {
            Section("Sources") {
                ForEach(app.sources.filter { $0.kind != .suwayomi }, id: \.id) { row($0) }
            }
            ForEach(app.servers.filter { $0.kind == .suwayomi }) { server in
                Section(server.name) {
                    ForEach(app.sources.filter { $0.id.rawValue.hasPrefix("suwayomi:\(server.id):") }, id: \.id) { row($0) }
                    NavigationLink(value: server) { Label("Extensions", systemImage: "puzzlepiece.extension") }
                }
            }
            Section {
                NavigationLink { ServersScreen() } label: { Label("Add a Server", systemImage: "plus") }
            } footer: { Text("Connect Suwayomi to use Tachiyomi extensions, or Komga and Kavita to read your own collection.") }
        }
    }

    private func row(_ source: any MangaSource) -> some View {
        NavigationLink(value: source.id) {
            Label {
                VStack(alignment: .leading) {
                    Text(source.name)
                    if source.name != source.kind.name { Text(source.kind.name).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: { Image(systemName: source.kind.symbol) }
        }
    }
}

/// Searches all sources at once and shows each one's results as they arrive.
private struct GlobalSearch: View {
    @Environment(AppModel.self) private var app
    let query: String

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(app.sources, id: \.id) { SourceResults(source: $0, query: query) }
            }
            .padding(.vertical, 12)
        }
    }
}

private struct SourceResults: View {
    @Environment(AppModel.self) private var app
    let source: any MangaSource
    let query: String
    @State private var results: [MangaSummary]?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: source.id) {
                HStack {
                    Text(source.name).font(.title3.weight(.semibold))
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain).padding(.horizontal, 16)
            if let problem {
                Text(problem).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
            } else if let results, results.isEmpty {
                Text("No matches").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        if let results {
                            ForEach(results) { BrowseCell(summary: $0, source: source.id).frame(width: 112) }
                        } else {
                            ForEach(0..<5, id: \.self) { _ in CoverCell(title: "Loading", cover: nil, source: source.id).frame(width: 112) }
                                .redacted(reason: .placeholder)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
            }
        }
        .task {
            guard results == nil else { return }
            do { results = try await source.search(query, filters: [], page: 0).items } catch {
                if !error.isCancellation { problem = error.explanation }
            }
        }
    }
}

struct BrowseCell: View {
    @Environment(AppModel.self) private var app
    @Environment(\.savedManga) private var saved
    let summary: MangaSummary
    let source: SourceID

    var body: some View {
        let route = MangaRoute(summary, source: source)
        MangaLink(route: route) {
            CoverCell(title: summary.title, cover: summary.cover, source: source, isInLibrary: saved.contains(route.id))
        }
        .contextMenu {
            let isSaved = saved.contains(route.id)
            Button(isSaved ? "Remove from Library" : "Add to Library", systemImage: isSaved ? "bookmark.slash" : "bookmark") {
                Task {
                    do {
                        let manga = try await app.store.remember(summary, from: source)
                        try await app.store.setInLibrary(!isSaved, manga: [manga.id])
                        if !isSaved { try await app.refresh(manga) }
                    } catch { app.show(error) }
                }
            }
        }
    }
}

extension EnvironmentValues { @Entry var savedManga: Set<String> = [] }

/// One source: popular, latest, and search with filters.
struct SourceScreen: View {
    @Environment(AppModel.self) private var app
    let sourceID: SourceID

    private enum Mode: Hashable { case popular, latest, search }

    @State private var mode = Mode.popular
    @State private var query = ""
    @State private var searched = ""
    @State private var filters: [SourceFilter] = []
    @State private var defaults: [SourceFilter]?
    @State private var showsFilters = false
    @State private var items: [MangaSummary] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var problem: (any Error)?
    @State private var reload = 0
    @State private var saved: Set<String> = []

    private struct Request: Equatable { let mode: Mode; let query: String; let filters: [SourceFilter]; let reload: Int }

    var body: some View {
        if let source = app.source(sourceID) { content(source) } else {
            ContentUnavailableView("Source unavailable", systemImage: "questionmark.folder",
                                   description: Text("Its server was removed, or the extension was uninstalled."))
        }
    }

    private func content(_ source: any MangaSource) -> some View {
        ScrollView {
            if source.supportsLatest || mode == .search {
                Picker("Listing", selection: $mode) {
                    Text("Popular").tag(Mode.popular)
                    if source.supportsLatest { Text("Latest").tag(Mode.latest) }
                    if mode == .search { Text("Results").tag(Mode.search) }
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
            }
            CoverGrid {
                ForEach(items) { item in
                    BrowseCell(summary: item, source: sourceID)
                        .onAppear { if item.id == items.last?.id { Task { await loadMore(source) } } }
                }
                if items.isEmpty, isLoading {
                    ForEach(0..<12, id: \.self) { _ in CoverCell(title: "Loading title", cover: nil, source: sourceID) }.redacted(reason: .placeholder)
                }
            }
            if isLoading, !items.isEmpty { ProgressView().padding() }
            if let problem {
                ProblemView(error: problem) {
                    self.problem = nil
                    if items.isEmpty { reload += 1 } else { Task { await loadMore(source) } }
                }
            } else if items.isEmpty, !isLoading, !hasMore {
                if searched.isEmpty { ContentUnavailableView("Nothing found", systemImage: "magnifyingglass") } else {
                    ContentUnavailableView.search(text: searched)
                }
            }
        }
        .environment(\.savedManga, saved)
        .navigationTitle(source.name).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(source.name)")
        .onSubmit(of: .search) { search(query) }
        .onChange(of: query) { if query.isEmpty, !searched.isEmpty { search("") } }
        .toolbar {
            Button("Filters", systemImage: filters == (defaults ?? []) ? "slider.horizontal.3" : "slider.horizontal.2.square") { showsFilters = true }
        }
        .sheet(isPresented: $showsFilters) {
            FilterSheet(source: source, filters: filters, defaults: $defaults) { new in
                filters = new
                mode = .search
            }
        }
        .refreshable { reload += 1 }
        .task(id: Request(mode: mode, query: searched, filters: filters, reload: reload)) { await loadFirst(source) }
        .observing($saved) { try LibraryStore.savedIDs($0) }
        .themedBackground()
    }

    private func search(_ text: String) {
        searched = text.trimmingCharacters(in: .whitespacesAndNewlines)
        mode = searched.isEmpty && filters == (defaults ?? []) ? .popular : .search
    }

    @State private var loaded: Request?

    private func loadFirst(_ source: any MangaSource) async {
        let request = Request(mode: mode, query: searched, filters: filters, reload: reload)
        guard loaded != request else { return } // Coming back from a manga keeps the list.
        (items, page, hasMore, problem) = ([], 0, true, nil)
        isLoading = false
        await loadMore(source)
        if !Task.isCancelled, problem == nil { loaded = request }
    }

    private func loadMore(_ source: any MangaSource) async {
        guard hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let (mode, searched, filters, page) = (mode, searched, filters, page)
        do {
            let result = switch mode {
            case .popular: try await source.browse(.popular, page: page)
            case .latest: try await source.browse(.latest, page: page)
            case .search: try await source.search(searched, filters: filters, page: page)
            }
            // The request may have changed while this was loading.
            guard !Task.isCancelled, mode == self.mode, searched == self.searched, filters == self.filters, page == self.page else { return }
            let known = Set(items.map(\.id))
            var seen = known
            items += result.items.filter { seen.insert($0.id).inserted }
            self.page += 1
            // A page with nothing new would otherwise load forever.
            hasMore = result.hasMore && seen.count > known.count
        } catch { if !error.isCancellation { problem = error } }
    }
}
