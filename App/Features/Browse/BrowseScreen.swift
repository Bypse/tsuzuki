import LibraryKit
import SourceKit
import SwiftUI

struct SourceRoute: Hashable {
    let id: SourceID
    var showsLatest = false
}

func languageName(_ code: String) -> String {
    ["all", "", "other", "localsourcelang"].contains(code) ? "Multi" : Locale.current.localizedString(forIdentifier: code) ?? code
}

struct BrowseScreen: View {
    @Environment(AppModel.self) private var app
    @State private var section = Part.sources
    @State private var query = ""
    @State private var searched = ""
    @State private var isSearching = false

    enum Part: String, CaseIterable { case sources, extensions, migrate }

    var body: some View {
        MangaStack {
            Group {
                if !searched.isEmpty { GlobalSearch(query: searched).id(searched) } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            picker
                            switch section {
                            case .sources: SourceList()
                            case .extensions: ExtensionList(query: query)
                            case .migrate: MigrationSources()
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 20).frame(maxWidth: 760).frame(maxWidth: .infinity)
                    }
                    .refreshable { for server in app.extensions.servers { await app.extensions.load(server, refreshing: section == .extensions) } }
                }
            }
            .searchField($query, isShown: $isSearching, prompt: section == .extensions ? "Search extensions" : "Search every source") {
                if section != .extensions { searched = query.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .onChange(of: query) { if query.isEmpty { searched = "" } }
            .onChange(of: section) { (query, searched, isSearching) = ("", "", false) }
            .mainHeader("Browse")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Search", systemImage: "magnifyingglass") { isSearching = true } }
                if section == .extensions, let server = app.extensions.servers.first {
                    ToolbarItem(placement: .topBarTrailing) { RepositoriesButton(server: server, others: Array(app.extensions.servers.dropFirst())) }
                }
                ToolbarItem(placement: .topBarTrailing) { LanguageMenu() }
            }
            .navigationDestination(for: SourceRoute.self) { SourceScreen(sourceID: $0.id, showsLatest: $0.showsLatest) }
            .navigationDestination(for: OptionsRoute.self) { SourceOptionsScreen(sourceID: $0.source) }
            .navigationDestination(for: MigrationList.self) { MigrationListScreen(sourceID: $0.source) }
            .themedBackground()
        }
    }

    private var picker: some View {
        let updates = app.extensions.updateCount
        return Picker("Section", selection: $section) {
            Text("Sources").tag(Part.sources)
            Text(updates > 0 ? "Extensions (\(updates))" : "Extensions").tag(Part.extensions)
            Text("Migrate").tag(Part.migrate)
        }
        .pickerStyle(.segmented).controlSize(.large)
    }
}

/// Hides languages someone doesn't read, for sources and extensions alike.
private struct LanguageMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        let codes = Set(app.sources.map(\.language) + app.extensions.lists.values.joined().map(\.lang)).filter { languageName($0) != "Multi" }
            .sorted { languageName($0) < languageName($1) }
        Menu("Languages", systemImage: "translate") {
            if codes.isEmpty { Text("Your sources cover several languages") } else {
                Button("Show All") { app.preferences.hiddenLanguages = [] }
                Button("Hide All") { app.preferences.hiddenLanguages = Set(codes) }
                Divider()
            }
            ForEach(codes, id: \.self) { code in
                Toggle(languageName(code), isOn: Binding(get: { !app.preferences.hiddenLanguages.contains(code) }, set: { on in
                    if on { app.preferences.hiddenLanguages.remove(code) } else { app.preferences.hiddenLanguages.insert(code) }
                }))
            }
        }
        .menuActionDismissBehavior(.disabled)
    }
}

// MARK: - Sources

private struct SourceList: View {
    @Environment(AppModel.self) private var app
    @State private var editing: Server?

    private struct Block: Identifiable { let id: String; let sources: [any MangaSource] }

    private var blocks: [Block] {
        let pinned = Set(app.preferences.pinnedSources)
        let visible = app.sources.filter { !app.preferences.hiddenLanguages.contains($0.language) }
        var result: [Block] = []
        if let last = app.preferences.lastSource, let source = app.sources.first(where: { $0.id.rawValue == last }) {
            result.append(Block(id: "Last used", sources: [source]))
        }
        let favorites = app.sources.filter { pinned.contains($0.id.rawValue) }
        if !favorites.isEmpty { result.append(Block(id: "Pinned", sources: favorites)) }
        let others = Dictionary(grouping: visible.filter { !pinned.contains($0.id.rawValue) }) { languageName($0.language) }
        let mine = languageName(Locale.current.language.languageCode?.identifier ?? "en")
        let order = others.keys.sorted { a, b in
            func rank(_ name: String) -> Int { name == "Multi" ? 0 : name == mine ? 1 : 2 }
            return (rank(a), a) < (rank(b), b)
        }
        return result + order.map { name in
            Block(id: name, sources: (others[name] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { block in
                RowHeading(block.id).padding(.top, 12).padding(.bottom, 4)
                ForEach(block.sources, id: \.id) { row($0) }
            }
            NavigationLink(value: Page.servers) {
                Label("Add a Server", systemImage: "plus").font(.body.weight(.semibold)).foregroundStyle(.tint)
                    .frame(maxWidth: .infinity, minHeight: 50).background(.fill.tertiary, in: .rect(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain).padding(.top, 18)
            Text("Connect Suwayomi to use Tachiyomi extensions, or Komga and Kavita to read your own collection.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { ServerForm(kind: $0.kind, server: $0) }
    }

    private func row(_ source: any MangaSource) -> some View {
        let isPinned = app.preferences.pinnedSources.contains(source.id.rawValue)
        let facts: [String?] = source.kind == .files ? ["CBZ, ZIP and PDF"] : [languageName(source.language), source.isAdult ? "18+" : nil]
        return HStack(spacing: 0) {
            NavigationLink(value: SourceRoute(id: source.id)) {
                HStack(spacing: 14) {
                    SourceIcon(source: source)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name).font(.body.weight(.medium)).lineLimit(1)
                        Text(facts.compactMap(\.self).joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 58).contentShape(.rect)
            }
            .buttonStyle(.plain)
            settings(source)
            RowButton(title: isPinned ? "Unpin \(source.name)" : "Pin \(source.name)", symbol: isPinned ? "pin.fill" : "pin", isOn: isPinned) {
                app.haptic()
                withAnimation(.snappy) {
                    if isPinned { app.preferences.pinnedSources.removeAll { $0 == source.id.rawValue } } else { app.preferences.pinnedSources.append(source.id.rawValue) }
                }
            }
            if source.supportsLatest {
                NavigationLink(value: SourceRoute(id: source.id, showsLatest: true)) { icon("Latest from \(source.name)", "bolt") }
                    .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func settings(_ source: any MangaSource) -> some View {
        switch source.kind {
        case .mangaDex: NavigationLink(value: Page.mangaDex) { icon("\(source.name) Settings", "gearshape.fill") }.buttonStyle(.plain)
        case .komga, .kavita:
            if let server = app.servers.first(where: { source.id.rawValue.hasSuffix(":\($0.id)") }) {
                RowButton(title: "\(source.name) Settings", symbol: "gearshape.fill") { editing = server }
            }
        case .files: AddFilesButton().labelStyle(.iconOnly).font(.title3).foregroundStyle(.secondary).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
        case .suwayomi:
            if source.hasOptions { NavigationLink(value: OptionsRoute(source: source.id)) { icon("\(source.name) Settings", "gearshape.fill") }.buttonStyle(.plain) }
        }
    }

    private func icon(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly).font(.title3).foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(.rect)
    }
}

/// The source's own icon, or a symbol for the kind of service.
struct SourceIcon: View {
    let source: any MangaSource
    var body: some View { RemoteIcon(icon: source.icon, source: source, symbol: source.kind.symbol, color: source.kind.color) }
}

struct RemoteIcon: View {
    @Environment(AppModel.self) private var app
    let icon: ImageRef?
    let source: (any MangaSource)?
    let symbol: String
    let color: Color
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else {
                color.overlay { Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.white) }
            }
        }
        .frame(width: 42, height: 42).clipShape(.rect(cornerRadius: 9, style: .continuous)).accessibilityHidden(true)
        .task(id: icon) { if let icon { image = try? await app.images.image(icon, style: ImageStyle(maxWidth: 200), from: source) } }
    }
}

/// Searches all sources at once and shows each one's results as they arrive.
private struct GlobalSearch: View {
    @Environment(AppModel.self) private var app
    let query: String

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(app.sources.filter { !app.preferences.hiddenLanguages.contains($0.language) }, id: \.id) { SourceResults(source: $0, query: query) }
            }
            .padding(.vertical, 12)
        }
    }
}

struct SourceResults: View {
    @Environment(AppModel.self) private var app
    let source: any MangaSource
    let query: String
    /// A manga to leave out, by its identifier.
    var excluded: String?
    var busy: String?
    /// Set to choose a result instead of opening it.
    var choose: ((MangaSummary) -> Void)?
    @State private var results: [MangaSummary]?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if choose == nil {
                NavigationLink(value: SourceRoute(id: source.id)) {
                    HStack {
                        Text(source.name).font(.title3.weight(.semibold))
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain).padding(.horizontal, 16)
            } else { Text(source.name).font(.title3.weight(.semibold)).padding(.horizontal, 16).accessibilityAddTraits(.isHeader) }
            if let problem {
                Text(problem).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
            } else if let results, results.isEmpty {
                Text("No matches").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        if let results {
                            ForEach(results) { cell($0).frame(width: 112) }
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
            do {
                results = try await source.search(query, filters: [], page: 0).items
                    .filter { ItemKey(source: source.id, remoteID: $0.id).description != excluded }
            } catch {
                if !error.isCancellation { problem = error.explanation }
            }
        }
    }

    @ViewBuilder
    private func cell(_ item: MangaSummary) -> some View {
        if let choose {
            Button { choose(item) } label: {
                CoverCell(title: item.title, cover: item.cover, source: source.id, width: 112)
                    .overlay(alignment: .top) {
                        if busy == ItemKey(source: source.id, remoteID: item.id).description {
                            Color.black.opacity(0.5).aspectRatio(Metrics.coverRatio, contentMode: .fit).overlay { ProgressView().tint(.white) }
                                .clipShape(.rect(cornerRadius: app.preferences.coverCorners, style: .continuous))
                        }
                    }
            }
            .buttonStyle(.plain)
        } else { BrowseCell(summary: item, source: source.id) }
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
                        if isSaved { await app.removeFromLibrary([route.id]); return }
                        let manga = try await app.store.remember(summary, from: source)
                        await app.addToLibrary([manga.id])
                        try await app.refresh(manga)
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

    init(sourceID: SourceID, showsLatest: Bool = false) {
        self.sourceID = sourceID
        _mode = State(initialValue: showsLatest ? .latest : .popular)
    }

    @State private var mode: Mode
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

    private struct Request: Equatable { let mode: Mode; let query: String; let filters: [SourceFilter]; let reload: Int; let files: Int }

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
                    Text(source.kind == .files ? "All" : "Popular").tag(Mode.popular)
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
                if searched.isEmpty, source.kind == .files {
                    ContentUnavailableView {
                        Label("No files yet", systemImage: "folder")
                    } description: {
                        Text("Add CBZ, ZIP or PDF files, or folders of pictures. You can also put folders in On My \(UIDevice.current.localizedModel), Tsuzuki, Manga in the Files app.")
                    } actions: { AddFilesButton().buttonStyle(.glassProminent).controlSize(.large) }
                } else if searched.isEmpty { ContentUnavailableView("Nothing found", systemImage: "magnifyingglass") } else {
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
            if source.kind == .files { AddFilesButton() } else {
                Button("Filters", systemImage: filters == (defaults ?? []) ? "slider.horizontal.3" : "slider.horizontal.2.square") { showsFilters = true }
            }
        }
        .sheet(isPresented: $showsFilters) {
            FilterSheet(source: source, filters: filters, defaults: $defaults) { new in
                filters = new
                mode = .search
            }
        }
        .onAppear { app.preferences.lastSource = sourceID.rawValue }
        .refreshable { reload += 1 }
        .task(id: Request(mode: mode, query: searched, filters: filters, reload: reload, files: app.fileChanges)) { await loadFirst(source) }
        .observing($saved) { try LibraryStore.savedIDs($0) }
        .themedBackground()
    }

    private func search(_ text: String) {
        searched = text.trimmingCharacters(in: .whitespacesAndNewlines)
        mode = searched.isEmpty && filters == (defaults ?? []) ? .popular : .search
    }

    @State private var loaded: Request?

    private func loadFirst(_ source: any MangaSource) async {
        let request = Request(mode: mode, query: searched, filters: filters, reload: reload, files: app.fileChanges)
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
