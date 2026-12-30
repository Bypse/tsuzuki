import LibraryKit
import SwiftUI

/// Groups feed items under day headings.
func byDay(_ items: [FeedItem], date: (FeedItem) -> Date?) -> [(day: Date, items: [FeedItem])] {
    var result: [(day: Date, items: [FeedItem])] = []
    for item in items {
        let day = Calendar.current.startOfDay(for: date(item) ?? .distantPast)
        if result.last?.day == day { result[result.count - 1].items.append(item) } else { result.append((day, [item])) }
    }
    return result
}

func dayTitle(_ day: Date) -> String {
    if Calendar.current.isDateInToday(day) { return "Today" }
    if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
    return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
}

struct UpdatesScreen: View {
    @Environment(AppModel.self) private var app
    @State private var items: [FeedItem]?
    @State private var reading: ReaderRequest?

    var body: some View {
        MangaStack {
            Group {
                if let items, items.isEmpty {
                    ContentUnavailableView {
                        Label("No new chapters", systemImage: "sparkles")
                    } description: { Text("New chapters for manga in your library appear here.") } actions: {
                        Button("Check Now") { Task { await app.updater.run() } }.buttonStyle(.glassProminent).disabled(app.updater.isRunning)
                    }
                } else {
                    List {
                        ForEach(byDay(items ?? []) { $0.chapter.foundAt }, id: \.day) { group in
                            Section(dayTitle(group.day)) { ForEach(group.items) { row($0) } }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await app.updater.run() }
                }
            }
            .navigationTitle("Updates")
            .toolbar {
                if let progress = app.updater.progress {
                    ToolbarItem { Text("\(progress.done) of \(progress.total)").font(.caption).monospacedDigit().padding(.horizontal, 8) }
                } else {
                    ToolbarItem { Button("Check for Updates", systemImage: "arrow.clockwise") { Task { await app.updater.run() } } }
                }
            }
            .themedBackground()
        }
        .observing($items) { try LibraryStore.updates($0) }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
    }

    private func row(_ item: FeedItem) -> some View {
        FeedRow(item: item, caption: [item.chapter.name, item.chapter.scanGroup].compactMap(\.self).joined(separator: " · ")) {
            reading = ReaderRequest(manga: item.manga, chapterID: item.chapter.id)
        }
        .opacity(item.chapter.isRead ? 0.5 : 1)
        .swipeActions(edge: .leading) {
            Button(item.chapter.isRead ? "Unread" : "Read", systemImage: item.chapter.isRead ? "circle" : "checkmark") {
                Task { await app.setRead(!item.chapter.isRead, [item.chapter], in: item.manga) }
            }.tint(.blue)
        }
        .swipeActions {
            if item.download == nil {
                Button("Download", systemImage: "arrow.down") { Task { await app.downloads.add([item.chapter]) } }.tint(.indigo)
            }
        }
    }
}

/// The cover opens the manga; the rest of the row opens the chapter.
struct FeedRow: View {
    @Environment(\.openURL) private var openURL
    let item: FeedItem
    let caption: String
    let read: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            MangaLink(route: MangaRoute(item.manga)) {
                CoverView(cover: item.manga.cover, source: item.manga.source, width: 50, cornerRadius: 8).frame(width: 50)
            }
            .fixedSize().accessibilityLabel("Open \(item.manga.title)")
            Button { if let url = item.chapter.externalURL { openURL(url) } else { read() } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.manga.title).font(.body.weight(.medium)).lineLimit(1)
                        Text(caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    DownloadMark(download: item.download)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        // Without this, the list draws the cover's link arrow in the middle of the row.
        .navigationLinkIndicatorVisibility(.hidden)
    }
}
