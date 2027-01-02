import LibraryKit
import SourceKit
import SwiftUI

/// Every marked page, or one manga's.
struct BookmarksRoute: Hashable { var manga: Manga? }

struct BookmarksScreen: View {
    @Environment(AppModel.self) private var app
    var manga: Manga?

    @State private var pages: [BookmarkedPage]?
    @State private var reading: ReaderRequest?
    @State private var isEditing = false

    private var groups: [(manga: Manga, pages: [BookmarkedPage])] {
        var result: [(manga: Manga, pages: [BookmarkedPage])] = []
        for page in pages ?? [] {
            if result.last?.manga.id == page.manga.id { result[result.count - 1].pages.append(page) } else { result.append((page.manga, [page])) }
        }
        return result
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(groups, id: \.manga.id) { group in
                    if manga == nil { RowHeading(group.manga.title).padding(.horizontal, 16).padding(.top, 10) }
                    CoverGrid { ForEach(group.pages) { cell($0) } }
                }
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if pages?.isEmpty == true {
                ContentUnavailableView("No bookmarked pages", systemImage: "bookmark",
                                       description: Text("While reading, hold a page and choose Bookmark This Page."))
            }
        }
        .navigationTitle("Bookmarks").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pages?.isEmpty == false { Button(isEditing ? "Done" : "Edit") { withAnimation(.snappy) { isEditing.toggle() } } }
        }
        .themedBackground()
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
        .observing($pages, id: manga?.id) { [id = manga?.id] in try LibraryStore.bookmarkedPages($0, of: id) }
        .onChange(of: pages?.isEmpty) { if pages?.isEmpty == true { isEditing = false } }
    }

    private func cell(_ page: BookmarkedPage) -> some View {
        let place = [page.chapter?.name, "Page \(page.bookmark.page + 1)"].compactMap(\.self)
        return Button { if isEditing { remove(page) } else { open(page) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                PagePreview(page: page)
                    .overlay(alignment: .topTrailing) {
                        if isEditing {
                            Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, .red).padding(6)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) { ForEach(place, id: \.self) { Text($0) } }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(.rect).accessibilityElement(children: .ignore)
            .accessibilityLabel((isEditing ? "Remove " : "") + ([page.manga.title] + place).joined(separator: ", ")).accessibilityAddTraits(.isButton)
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Remove Bookmark", systemImage: "bookmark.slash", role: .destructive) { remove(page) } }
    }

    private func open(_ page: BookmarkedPage) {
        guard let chapter = page.chapter else { app.show("The source no longer has this chapter.", symbol: "exclamationmark.triangle.fill"); return }
        reading = ReaderRequest(manga: page.manga, chapterID: chapter.id, page: page.bookmark.page)
    }

    private func remove(_ page: BookmarkedPage) { Task { await app.removePageBookmarks([page.bookmark]) } }
}

private struct PagePreview: View {
    @Environment(AppModel.self) private var app
    let page: BookmarkedPage
    @State private var image: UIImage?

    var body: some View {
        Color.clear.aspectRatio(Metrics.coverRatio, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() } else {
                    Rectangle().fill(.fill.tertiary).overlay { Image(systemName: "bookmark").font(.title2).foregroundStyle(.tertiary) }
                }
            }
            .clipShape(.rect(cornerRadius: app.preferences.coverCorners, style: .continuous))
            .task(id: page.id) { await load() }
    }

    private func load() async {
        let file = SavedPictures.preview(page.id)
        if let saved = await Task.detached(operation: { UIImage(contentsOfFile: file.path) }).value { image = saved; return }
        // Restored from a backup, which has no pictures in it: fetch the page and keep a small copy.
        guard let chapter = page.chapter, let refs = try? await app.pages(of: chapter, in: page.manga), refs.indices.contains(page.bookmark.page),
              let data = try? await app.images.data(refs[page.bookmark.page], from: app.source(page.manga.source)) else { return }
        image = await Task.detached {
            guard let small = try? PageExport.preview(data) else { return nil }
            try? SavedPictures.write(small, to: file)
            return UIImage(data: small)
        }.value
    }
}
