import LibraryKit
import SourceKit
import SwiftUI

struct LibraryFilter: Equatable {
    var unread = false, started = false, downloaded = false, completed = false
    var isActive: Bool { unread || started || downloaded || completed }

    func matches(_ item: ShelfItem) -> Bool {
        (!unread || item.unread > 0) && (!downloaded || item.downloaded > 0)
            && (!started || item.manga.lastReadAt != nil) && (!completed || item.manga.status == .completed)
    }
}

struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    let openBrowse: () -> Void

    @State private var items: [ShelfItem]?
    @State private var categories: [LibraryCategory] = []
    @State private var memberships: [String: Set<String>] = [:]
    @State private var category: String?
    @State private var query = ""
    @State private var filter = LibraryFilter()
    @State private var selection: Set<String>?
    @State private var sheet: Sheet?
    @State private var confirmsRemoval = false
    @State private var removing: [String] = []
    @State private var isSearching = false
    @State private var reading: ReaderRequest?

    private enum Sheet: Identifiable {
        case categories, assign([String])
        var id: String { if case .assign = self { "assign" } else { "categories" } }
    }

    private var shown: [ShelfItem] {
        let matches = (items ?? []).filter { item in
            isIn(category, item) && filter.matches(item)
                && (query.isEmpty || item.manga.title.localizedStandardContains(query)
                    || (item.manga.authors + item.manga.artists).contains { $0.localizedStandardContains(query) })
        }
        return LibraryStore.sort(matches, by: app.preferences.librarySort, ascending: app.preferences.libraryAscending)
    }

    var body: some View {
        MangaStack {
            Group {
                if let items {
                    if items.isEmpty { empty } else { library }
                } else { Color.clear }
            }
            .searchField($query, isShown: $isSearching, prompt: "Title or author")
            .mainHeader(selection.map { $0.isEmpty ? "Select Manga" : "\($0.count) Selected" } ?? "Library")
            .toolbar { toolbar }
            .toolbarVisibility(selection == nil ? .automatic : .hidden, for: .tabBar)
            .themedBackground()
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .categories: CategoryEditor()
                case .assign(let ids): CategoryPicker(mangaIDs: ids) { selection = nil }
                }
            }
        }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
        .observing($items) { try LibraryStore.library($0) }
        .observing($categories) { try LibraryStore.categories($0) }
        .observing($memberships) { try LibraryStore.memberships($0) }
        .onChange(of: categories) { if let category, !categories.contains(where: { $0.id == category }) { self.category = nil } }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Your shelf is empty", systemImage: "books.vertical")
        } description: {
            Text("Find something to read, then tap the bookmark to keep it here.")
        } actions: {
            Button("Browse Manga", action: openBrowse).buttonStyle(.glassProminent).controlSize(.large)
        }
    }

    private var library: some View {
        ScrollView {
            if !categories.isEmpty { categoryBar }
            if let progress = app.updater.progress, progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                    Text("Checking \(progress.done) of \(progress.total)").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
            }
            let shown = shown
            if shown.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("Nothing here", systemImage: "line.3.horizontal.decrease",
                                           description: Text("No manga match this category and filter."))
                } else { ContentUnavailableView.search(text: query) }
            } else if app.preferences.libraryLayout == .list {
                LazyVStack(spacing: 0) { ForEach(shown) { item in cell(item) { LibraryRow(item: item) } } }
            } else {
                CoverGrid(isCompact: app.preferences.libraryLayout == .compact) {
                    ForEach(shown) { item in
                        cell(item) {
                            CoverCell(title: item.manga.title, cover: item.manga.cover, source: item.manga.source,
                                      unread: app.preferences.showUnreadBadges ? item.unread : 0,
                                      downloaded: app.preferences.showDownloadBadges ? item.downloaded : 0,
                                      isCompact: app.preferences.libraryLayout == .compact)
                        }
                        .overlay(alignment: .top) { if app.preferences.showContinueButton, selection == nil, item.unread > 0 { continueButton(item.manga) } }
                    }
                }
            }
        }
        .refreshable { await app.updater.run() }
        .animation(.snappy, value: app.preferences.libraryLayout)
        .safeAreaInset(edge: .bottom) { if let selection { selectionBar(selection) } }
        .confirmationDialog("Remove from library?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { remove(removing) }
        } message: { Text("Reading progress and downloads are kept.") }
    }

    /// Sits on the cover's lower corner, outside the link so that it can be tapped on its own.
    private func continueButton(_ manga: Manga) -> some View {
        Color.clear.aspectRatio(Metrics.coverRatio, contentMode: .fit).allowsHitTesting(false).overlay(alignment: .bottomTrailing) {
            Button("Continue \(manga.title)", systemImage: "play.fill") { Task { reading = await app.resumeRequest(manga) } }
                .labelStyle(.iconOnly).font(.footnote).foregroundStyle(.white).frame(width: 32, height: 32).background(.black.opacity(0.65), in: .circle)
                .frame(width: 44, height: 44).contentShape(.rect).buttonStyle(.plain)
        }
    }

    private func isIn(_ id: String?, _ item: ShelfItem) -> Bool {
        guard let id else { return true }
        if let rule = categories.first(where: { $0.id == id })?.rule { return rule.matches(item) }
        return memberships[item.id]?.contains(id) == true
    }

    private func count(_ id: String?) -> Int { (items ?? []).count { isIn(id, $0) } }

    private var categoryBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip("All", id: nil)
                ForEach(categories) { chip($0.name, id: $0.id, isSmart: $0.rule != nil) }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ name: String, id: String?, isSmart: Bool = false) -> some View {
        let isOn = category == id
        return Button { withAnimation(.snappy) { category = id } } label: {
            HStack(spacing: 5) {
                if isSmart { Image(systemName: "sparkles").font(.caption).accessibilityHidden(true) }
                Text(app.preferences.showCategoryCounts ? "\(name)  \(count(id))" : name)
            }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private func cell(_ item: ShelfItem, @ViewBuilder label: () -> some View) -> some View {
        if let selection {
            let isOn = selection.contains(item.id)
            Button {
                if isOn { self.selection?.remove(item.id) } else { self.selection?.insert(item.id) }
            } label: {
                label().overlay(alignment: .topLeading) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.4)))
                        .padding(6)
                }
                .opacity(isOn ? 1 : 0.75)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        } else {
            MangaLink(route: MangaRoute(item.manga)) { label() }
                .contextMenu {
                    Button("Mark All as Read", systemImage: "checkmark.circle") { Task { await markRead([item.id]) } }
                    Button("Categories", systemImage: "folder") { sheet = .assign([item.id]) }
                    Button("Select", systemImage: "checkmark.circle") { selection = [item.id] }
                    Divider()
                    Button("Remove from Library", systemImage: "bookmark.slash", role: .destructive) {
                        askToRemove([item.id])
                    }
                }
        }
    }

    private func selectionBar(_ ids: Set<String>) -> some View {
        GlassEffectContainer {
            HStack {
                Button("Read", systemImage: "checkmark.circle") { Task { await markRead(ids); selection = nil } }
                Spacer()
                Button("Download", systemImage: "arrow.down.circle") { Task { await download(ids); selection = nil } }
                Spacer()
                Button("Categories", systemImage: "folder") { sheet = .assign(Array(ids)) }
                Spacer()
                Button("Remove", systemImage: "bookmark.slash", role: .destructive) { askToRemove(Array(ids)) }
            }
            .labelStyle(.iconOnly).font(.title3)
            .padding(.horizontal, 26).padding(.vertical, 14)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .disabled(ids.isEmpty)
        .padding(.horizontal, 24).padding(.bottom, 8)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var app = app
        if let selection {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { self.selection = nil } }
            ToolbarItem(placement: .topBarTrailing) {
                let all = Set(shown.map(\.id))
                Button(selection == all ? "Deselect All" : "Select All") { self.selection = selection == all ? [] : all }
            }
        } else if items?.isEmpty == false {
            ToolbarItem(placement: .topBarTrailing) { Button("Search", systemImage: "magnifyingglass") { isSearching = true } }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Filter and Sort", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                    Section("Show only") {
                        Toggle("Unread", isOn: $filter.unread)
                        Toggle("Started", isOn: $filter.started)
                        Toggle("Downloaded", isOn: $filter.downloaded)
                        Toggle("Completed series", isOn: $filter.completed)
                    }
                    Picker("Sort by", selection: $app.preferences.librarySort) {
                        ForEach(LibrarySort.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Picker("Order", selection: $app.preferences.libraryAscending) {
                        Text("Ascending").tag(true)
                        Text("Descending").tag(false)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Select", systemImage: "checkmark.circle") { self.selection = [] }
                    Button("Check for Updates", systemImage: "arrow.clockwise") { Task { await app.updater.run() } }
                        .disabled(app.updater.isRunning)
                    Button("Edit Categories", systemImage: "folder") { sheet = .categories }
                    Picker("Layout", selection: $app.preferences.libraryLayout) {
                        ForEach(LibraryLayout.allCases, id: \.self) { Label($0.name, systemImage: $0.symbol).tag($0) }
                    }
                }
            }
        }
    }

    private func chapters(_ ids: Set<String>) async -> [(Manga, [ChapterItem])] {
        let manga = (items ?? []).map(\.manga).filter { ids.contains($0.id) }
        var result: [(Manga, [ChapterItem])] = []
        for item in manga {
            let id = item.id
            if let chapters = try? await app.store.read({ try LibraryStore.chapters($0, of: id) }) { result.append((item, chapters)) }
        }
        return result
    }

    private func markRead(_ ids: Set<String>) async {
        for (manga, chapters) in await chapters(ids) { await app.setRead(true, chapters.map(\.chapter).filter { !$0.isRead }, in: manga) }
    }

    private func download(_ ids: Set<String>) async {
        for (_, chapters) in await chapters(ids) {
            await app.downloads.add(chapters.filter { !$0.chapter.isRead && $0.download == nil }.reversed().map(\.chapter))
        }
        app.show("Added to downloads.", symbol: "arrow.down.circle.fill")
    }

    private func askToRemove(_ ids: [String]) {
        removing = ids
        if app.preferences.confirmsRemoval { confirmsRemoval = true } else { remove(ids) }
    }

    private func remove(_ ids: [String]) {
        selection = nil
        Task { await app.removeFromLibrary(ids) }
    }
}

extension LibrarySort {
    var name: String {
        switch self {
        case .title: "Title"
        case .lastRead: "Last read"
        case .recentlyAdded: "Date added"
        case .latestChapter: "Latest chapter"
        case .unread: "Unread chapters"
        }
    }
}

private struct LibraryRow: View {
    let item: ShelfItem

    var body: some View {
        HStack(spacing: 14) {
            CoverView(cover: item.manga.cover, source: item.manga.source, width: 52, cornerRadius: 8).frame(width: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.manga.title).font(.body.weight(.medium)).lineLimit(2)
                if !item.manga.authors.isEmpty {
                    Text(item.manga.authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if item.unread > 0 { Badge(text: "\(item.unread)").accessibilityLabel("\(item.unread) unread") }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .contentShape(.rect)
    }
}
