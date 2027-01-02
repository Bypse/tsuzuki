import LibraryKit
import SourceKit
import SwiftUI

/// How far a list has scrolled. Kept apart so that only the views using it redraw.
@MainActor @Observable
private final class ScrollPosition { var y: CGFloat = 0 }

struct ChapterFilter: Equatable {
    var unread = false, downloaded = false, bookmarked = false
    var group: String?
    var isActive: Bool { unread || downloaded || bookmarked || group != nil }

    func matches(_ item: ChapterItem) -> Bool {
        (!unread || !item.chapter.isRead) && (!downloaded || item.isDownloaded) && (!bookmarked || item.chapter.isBookmarked)
            && (group == nil || item.chapter.scanGroup == group)
    }
}

struct MangaScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.navigate) private var navigate
    let route: MangaRoute

    @State private var manga: Manga?
    @State private var chapters: [ChapterItem] = []
    @State private var palette: CoverPalette?
    @State private var problem: (any Error)?
    @State private var isRefreshing = false
    @State private var filter = ChapterFilter()
    @State private var oldestFirst = false
    @State private var selection: Set<String>?
    @State private var reading: ReaderRequest?
    @State private var sheet: Sheet?
    @State private var showsFullSynopsis = false
    @State private var titleIsHidden = false
    @State private var position = ScrollPosition()
    @State private var hasOpened = false
    @State private var confirmsRemoval = false
    @State private var confirmsDeletion = false

    private enum Sheet: String, Identifiable { case categories, tracking; var id: String { rawValue } }

    private var tint: Color { app.preferences.coverColors ? palette?.tint ?? app.preferences.accent.color : app.preferences.accent.color }
    private var all: [Chapter] { chapters.map(\.chapter) }
    /// Without repeats from other groups, if those are hidden.
    private var releases: [ChapterItem] {
        app.preferences.hidesDuplicateChapters && filter.group == nil ? Feed.hidingDuplicates(chapters) : chapters
    }
    private var shown: [ChapterItem] {
        let matches = releases.filter(filter.matches)
        return oldestFirst ? matches.reversed() : matches
    }

    var body: some View {
        List {
            Group {
                VStack(spacing: 20) {
                    header
                    if let manga { details(manga) }
                }
                .padding(.bottom, 12).listRowSeparator(.hidden)
                chapterList
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        .listStyle(.plain).environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
        .background(alignment: .top) { Backdrop(position: position) { backdrop } }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onScrollGeometryChange(for: CGFloat.self) { min(700, $0.contentOffset.y + $0.contentInsets.top) } action: { position.y = $1 }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 230 } action: { titleIsHidden = $1 }
        .confirmationDialog("Remove from library?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await app.removeFromLibrary([route.id]) } }
        } message: { Text("Reading progress and downloads are kept.") }
        .confirmationDialog("Delete these files?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete Files", role: .destructive, action: deleteFiles)
        } message: { Text("This deletes Tsuzuki's copy of \(route.title), with your progress and bookmarks. It can't be undone.") }
        .navigationTitle(selection.map { "\($0.count) Selected" } ?? (titleIsHidden ? route.title : ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbarVisibility(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) { bottomBar }
        .refreshable { await refresh() }
        .themedBackground()
        .tint(tint)
        .task { await open() }
        .observing($manga, id: route.id) { [id = route.id] in try Manga.fetchOne($0, key: id) }
        .observing($chapters, id: route.id) { [id = route.id] in try LibraryStore.chapters($0, of: id) }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .categories: CategoryPicker(mangaIDs: [route.id])
            case .tracking: if let manga { TrackingSheet(manga: manga) }
            }
        }
    }

    // MARK: Header

    private var backdrop: some View {
        ZStack {
            CoverView(cover: manga?.cover ?? route.cover, source: route.source, width: 180, cornerRadius: 0)
                .scaledToFill().blur(radius: 46).opacity(0.5)
            if app.preferences.coverColors, let palette { palette.backdrop.opacity(0.65) }
        }
        .frame(height: 560).frame(maxWidth: .infinity).clipped()
        .mask { LinearGradient(colors: [.black, .black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom) }
        .animation(.easeOut(duration: 0.4), value: palette)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var header: some View {
        let wide = sizeClass == .regular
        let layout = wide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 28)) : AnyLayout(VStackLayout(spacing: 18))
        return layout {
            CoverView(cover: manga?.cover ?? route.cover, source: route.source, width: 210, cornerRadius: 16) { image in
                Task.detached {
                    let result = CoverPalette.extract(from: image)
                    await MainActor.run { withAnimation(.easeOut(duration: 0.4)) { palette = result } }
                }
            }
            .frame(width: wide ? 210 : 172)
            .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
            VStack(alignment: wide ? .leading : .center, spacing: 6) {
                Text(manga?.title ?? route.title).font(.title.weight(.bold)).multilineTextAlignment(wide ? .leading : .center)
                    .textSelection(.enabled).accessibilityAddTraits(.isHeader)
                if let people = manga.map({ $0.authors + $0.artists.filter { !manga!.authors.contains($0) } }), !people.isEmpty {
                    Text(people.joined(separator: ", ")).font(.headline).foregroundStyle(tint)
                }
                Text([app.sourceName(route.source), manga?.status.name].compactMap(\.self).joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if wide { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 24).padding(.top, 8)
    }

    private func details(_ manga: Manga) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                action(manga.inLibrary ? "Saved" : "Add", manga.inLibrary ? "bookmark.fill" : "bookmark") { toggleLibrary(manga) }
                    .accessibilityLabel(manga.inLibrary ? "Remove from library" : "Add to library")
                if route.source != .files {
                    action("Download", "arrow.down.circle") { downloadUnread() }.accessibilityLabel("Download unread chapters")
                }
                action(manga.trackerID == nil ? "Track" : "Tracking", manga.trackerID == nil ? "chart.line.uptrend.xyaxis" : "checkmark.seal.fill") {
                    sheet = .tracking
                }
            }
            if !manga.synopsis.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.markdown(manga.synopsis)).font(.callout).lineSpacing(2).lineLimit(showsFullSynopsis ? nil : 4)
                    if manga.synopsis.count > (sizeClass == .regular ? 340 : 150) || manga.synopsis.contains("\n") {
                        Button(showsFullSynopsis ? "Show Less" : "Show More") { withAnimation(.snappy) { showsFullSynopsis.toggle() } }
                            .font(.callout.weight(.semibold)).buttonStyle(.borderless)
                    }
                }
            }
            if !manga.genres.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(manga.genres, id: \.self) { genre in
                            Text(genre).font(.caption.weight(.medium)).padding(.horizontal, 11).padding(.vertical, 6)
                                .background(.fill.tertiary, in: .capsule)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal).padding(.horizontal, -20)
            }
        }
        .padding(.horizontal, 20)
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title3).contentTransition(.symbolEffect(.replace))
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(.fill.tertiary, in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(tint)
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Chapters

    @ViewBuilder
    private var chapterList: some View {
            HStack {
                Text(chapters.count == 1 ? "1 Chapter" : "\(chapters.count) Chapters").font(.title3.weight(.semibold))
                if isRefreshing { ProgressView().controlSize(.small) }
                Spacer()
                filterMenu
            }
            .padding(.horizontal, 20).padding(.vertical, 10).listRowSeparator(.hidden)
            if chapters.isEmpty {
                if let problem { ProblemView(error: problem) { Task { await refresh() } } } else if isRefreshing || manga?.refreshedAt == nil {
                    ForEach(0..<6, id: \.self) { _ in placeholder }.redacted(reason: .placeholder)
                } else {
                    ContentUnavailableView("No chapters", systemImage: "book.closed", description: Text("The source has none in your languages."))
                }
            } else if shown.isEmpty {
                ContentUnavailableView("No matching chapters", systemImage: "line.3.horizontal.decrease")
            }
            ForEach(shown) { item in
                row(item).alignmentGuide(.listRowSeparatorLeading) { _ in 20 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
    }

    private var placeholder: some View {
        VStack(alignment: .leading) { Text("Chapter 100"); Text("Group and date here").font(.caption) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 10)
    }

    private var filterMenu: some View {
        Menu("Filter Chapters", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
            Toggle("Unread", isOn: $filter.unread)
            Toggle("Downloaded", isOn: $filter.downloaded)
            Toggle("Bookmarked", isOn: $filter.bookmarked)
            let groups = Set(chapters.compactMap(\.chapter.scanGroup)).sorted()
            if groups.count > 1 {
                Picker("Group", selection: $filter.group) {
                    Text("Every group").tag(String?.none)
                    ForEach(groups, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.menu)
            }
            Divider()
            Toggle("Oldest first", isOn: $oldestFirst)
        }
        .labelStyle(.iconOnly).font(.title3)
    }

    private func row(_ item: ChapterItem) -> some View {
        let isSelected = selection?.contains(item.id)
        return Button {
            if let isSelected {
                if isSelected { selection?.remove(item.id) } else { selection?.insert(item.id) }
            } else { open(item.chapter) }
        } label: { ChapterRow(item: item, isSelected: isSelected) }
            .buttonStyle(.plain)
            // Only from the right edge: swiping the other way goes back.
            .swipeActions(edge: .trailing) {
                if selection == nil {
                    swipe(app.preferences.firstChapterAction, item)
                    if app.preferences.secondChapterAction != app.preferences.firstChapterAction { swipe(app.preferences.secondChapterAction, item) }
                }
            }
            .contextMenu {
                let chapter = item.chapter
                Button(chapter.isRead ? "Mark as Unread" : "Mark as Read", systemImage: chapter.isRead ? "circle" : "checkmark.circle") {
                    setRead(!chapter.isRead, [chapter])
                }
                Button("Mark Earlier as Read", systemImage: "checkmark.circle.badge.questionmark") {
                    guard let index = all.firstIndex(of: chapter) else { return }
                    setRead(true, all[(index + 1)...].filter { !$0.isRead })
                }
                Button(chapter.isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: chapter.isBookmarked ? "bookmark.slash" : "bookmark") {
                    Task { try? await app.store.setBookmarked(!chapter.isBookmarked, chapters: [chapter.id]) }
                }
                if chapter.isOwnFile { EmptyView() } else if item.download == nil {
                    Button("Download", systemImage: "arrow.down.circle") { Task { await app.downloads.add([chapter]) } }
                } else {
                    Button("Delete Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove([chapter]) } }
                }
                Button("Select", systemImage: "checkmark.circle") { selection = [chapter.id] }
            }
            .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }

    @ViewBuilder
    private func swipe(_ action: ChapterAction, _ item: ChapterItem) -> some View {
        let chapter = item.chapter
        switch action {
        case .none: EmptyView()
        case .read:
            Button(chapter.isRead ? "Unread" : "Read", systemImage: chapter.isRead ? "circle" : "checkmark") { setRead(!chapter.isRead, [chapter]) }.tint(.blue)
        case .bookmark:
            Button(chapter.isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: chapter.isBookmarked ? "bookmark.slash" : "bookmark") {
                Task { try? await app.store.setBookmarked(!chapter.isBookmarked, chapters: [chapter.id]) }
            }.tint(.orange)
        case .download:
            if item.download != nil {
                Button("Delete Download", systemImage: "trash") { Task { await app.downloads.remove([chapter]) } }.tint(.red)
            } else if chapter.externalURL == nil, !chapter.isOwnFile {
                Button("Download", systemImage: "arrow.down") { Task { await app.downloads.add([chapter]) } }.tint(.indigo)
            }
        }
    }

    // MARK: Bars

    @ViewBuilder
    private var bottomBar: some View {
        if let selection {
            let chosen = chapters.filter { selection.contains($0.id) }
            HStack {
                Button("Mark as Read", systemImage: "checkmark.circle") { setRead(true, chosen.map(\.chapter)); self.selection = nil }
                Spacer()
                Button("Mark as Unread", systemImage: "circle") { setRead(false, chosen.map(\.chapter)); self.selection = nil }
                if route.source != .files {
                    Spacer()
                    Button("Download", systemImage: "arrow.down.circle") {
                        Task { await app.downloads.add(chosen.reversed().map(\.chapter)) }
                        self.selection = nil
                    }
                    Spacer()
                    Button("Delete Downloads", systemImage: "trash", role: .destructive) {
                        Task { await app.downloads.remove(chosen.filter { $0.download != nil }.map(\.chapter)) }
                        self.selection = nil
                    }
                }
            }
            .labelStyle(.iconOnly).font(.title3).disabled(selection.isEmpty)
            .padding(.horizontal, 26).padding(.vertical, 14)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.horizontal, 24).padding(.bottom, 8)
        } else if let next = LibraryStore.resumeChapter(in: all) {
            let hasStarted = all.contains { $0.isRead || $0.isStarted }
            Button { open(next) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "play.fill").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(hasStarted ? "Continue \(next.name)" : "Start Reading").font(.headline)
                        if next.isStarted, !next.isRead {
                            Text("Page \(next.lastPage + 1)" + (next.pageCount.map { " of \($0)" } ?? "")).font(.caption).opacity(0.85)
                        }
                    }
                }
                // Cover colors are bright in dark mode, where white text would be hard to read.
                .foregroundStyle(colorScheme == .dark ? Color.black : .white)
                .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large)
            .padding(.bottom, 8)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let selection {
            ToolbarItem(placement: .primaryAction) {
                let visible = Set(shown.map(\.id))
                Button(selection == visible ? "Deselect All" : "Select All") { self.selection = selection == visible ? [] : visible }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { self.selection = nil } }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Select Chapters", systemImage: "checkmark.circle") { self.selection = [] }.disabled(chapters.isEmpty)
                    Button("Categories", systemImage: "folder") { sheet = .categories }.disabled(manga?.inLibrary != true)
                    Button("Bookmarked Pages", systemImage: "bookmark.square") { if let manga { navigate.open(BookmarksRoute(manga: manga)) } }.disabled(manga == nil)
                    if manga?.hasCustomCover == true {
                        Button("Use Original Cover", systemImage: "arrow.uturn.backward") { Task { do { try await app.store.setCover(nil, for: route.id) } catch { app.show(error) } } }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    if let manga, manga.inLibrary {
                        Button("Move to Another Source", systemImage: "arrow.left.arrow.right") { navigate.open(MigrationRoute(manga: manga)) }
                    }
                    if route.source == .files {
                        Button("Delete Files", systemImage: "trash", role: .destructive) { confirmsDeletion = true }.disabled(manga == nil)
                    }
                    if let url = manga?.webURL {
                        ShareLink(item: url)
                        Button("Open Website", systemImage: "safari") { openURL(url) }
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func open() async {
        if !hasOpened {
            hasOpened = true
            oldestFirst = app.preferences.oldestChaptersFirst
            filter.unread = app.preferences.onlyUnreadChapters
            filter.downloaded = app.preferences.onlyDownloadedChapters
        }
        do {
            let summary = MangaSummary(id: String(route.id.dropFirst(route.source.rawValue.count + 1)), title: route.title, cover: route.cover)
            let known = try await app.store.remember(summary, from: route.source)
            // Reopening shortly afterwards doesn't need another round trip.
            if (known.refreshedAt ?? .distantPast).timeIntervalSinceNow < -600 { await refresh() }
        } catch { app.show(error) }
    }

    private func deleteFiles() {
        guard let manga else { return }
        Task {
            do {
                try await app.deleteFiles(of: manga)
                navigate.back(1)
                app.show("Deleted \(manga.title).", symbol: "trash.fill")
            } catch { app.show(error) }
        }
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            guard let current = try await app.store.manga(route.id) else { return }
            try await app.refresh(current)
            problem = nil
        } catch {
            guard !error.isCancellation else { return }
            problem = error
            if !chapters.isEmpty { app.show(error) }
        }
    }

    private func open(_ chapter: Chapter) {
        if let url = chapter.externalURL { openURL(url); return }
        guard let manga else { return }
        reading = ReaderRequest(manga: manga, chapterID: chapter.id)
    }

    private func toggleLibrary(_ manga: Manga) {
        if !manga.inLibrary { Task { await app.addToLibrary([manga.id]) } } else if app.preferences.confirmsRemoval { confirmsRemoval = true } else {
            Task { await app.removeFromLibrary([manga.id]) }
        }
    }

    private func setRead(_ isRead: Bool, _ chapters: [Chapter]) {
        guard let manga, !chapters.isEmpty else { return }
        app.haptic()
        Task { await app.setRead(isRead, chapters, in: manga) }
    }

    private func downloadUnread() {
        let waiting = releases.filter { !$0.chapter.isRead && $0.download == nil && $0.chapter.externalURL == nil }.reversed().map(\.chapter)
        guard !waiting.isEmpty else { app.show("Every unread chapter is already saved or queued."); return }
        Task {
            await app.downloads.add(waiting)
            app.show(waiting.count == 1 ? "Downloading 1 chapter." : "Downloading \(waiting.count) chapters.", symbol: "arrow.down.circle.fill")
        }
    }
}

/// The cover's colors behind the header, moving with the list.
private struct Backdrop<Content: View>: View {
    let position: ScrollPosition
    @ViewBuilder let content: Content
    var body: some View { content.offset(y: -max(0, position.y)).ignoresSafeArea(edges: .top) }
}

struct ChapterRow: View {
    @Environment(AppModel.self) private var app
    let item: ChapterItem
    var isSelected: Bool?

    var body: some View {
        let chapter = item.chapter
        HStack(spacing: 12) {
            if let isSelected {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if chapter.isBookmarked { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.tint).accessibilityLabel("Bookmarked") }
                    Text(chapter.name).font(.body.weight(chapter.isRead ? .regular : .semibold))
                    if let subtitle = chapter.subtitle { Text(subtitle).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if chapter.externalURL != nil {
                Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary).accessibilityLabel("Opens the publisher's site")
            }
            DownloadMark(download: item.download)
        }
        .opacity(chapter.isRead ? 0.5 : 1)
        .padding(.horizontal, 20).padding(.vertical, 11)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(chapter.isRead ? "Read" : "")
    }

    private var caption: String {
        let chapter = item.chapter
        var parts: [String] = []
        if chapter.isStarted { parts.append("Page \(chapter.lastPage + 1)" + (chapter.pageCount.map { " of \($0)" } ?? "")) }
        if let date = chapter.date { parts.append(app.preferences.relativeDates ? date.formatted(.relative(presentation: .named)) : date.formatted(date: .abbreviated, time: .omitted)) }
        if let group = chapter.scanGroup { parts.append(group) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

struct DownloadMark: View {
    let download: Download?

    var body: some View {
        switch download?.state {
        case nil: EmptyView()
        case .done: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary).accessibilityLabel("Downloaded")
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Download failed")
        case .queued, .paused: Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Waiting to download")
        case .running:
            Gauge(value: Double(download?.finishedPages ?? 0), in: 0...Double(max(1, download?.totalPages ?? 1))) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity).scaleEffect(0.38).frame(width: 22, height: 22).tint(.accentColor)
                .accessibilityLabel("Downloading")
        }
    }
}
