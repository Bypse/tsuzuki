import LibraryKit
import SwiftUI

/// "Today", "3 days ago", or a date once it's more than a week away.
func dayTitle(_ day: Date, relative: Bool = true, now: Date = Date(), calendar: Calendar = .current) -> String {
    let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0
    if relative {
        switch distance {
        case 0: return "Today"
        case -1: return "Yesterday"
        case 1: return "Tomorrow"
        case -7 ... -2: return "\(-distance) days ago"
        case 2...7: return "In \(distance) days"
        default: break
        }
    }
    let isThisYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
    return day.formatted(isThisYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
}

struct UpdatesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var items: [FeedItem]?
    @State private var expanded: Set<String> = []
    @State private var reading: ReaderRequest?
    @State private var showsSettings = false

    var body: some View {
        MangaStack {
            Group {
                if let items, items.isEmpty {
                    ContentUnavailableView {
                        Label("No new chapters", systemImage: "bolt.fill")
                    } description: { Text("New chapters for manga in your library appear here.") } actions: {
                        Button("Check Now") { Task { await app.updater.run() } }.buttonStyle(.glassProminent).disabled(app.updater.isRunning)
                    }
                } else { list }
            }
            .mainHeader("Updates")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: Page.upcoming) { Label("Upcoming", systemImage: "calendar") }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { Button("Update Settings", systemImage: "gearshape") { showsSettings = true } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Check for Updates", systemImage: "arrow.clockwise") { Task { await app.updater.run() } }.disabled(app.updater.isRunning)
                        Button("Mark All as Read", systemImage: "checkmark.circle") { Task { await markAllRead() } }
                            .disabled((items ?? []).allSatisfy(\.chapter.isRead))
                    }
                }
            }
            .themedBackground()
        }
        .observing($items) { try LibraryStore.updates($0) }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                UpdateSettingsScreen()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { showsSettings = false } } }
            }
        }
    }

    private var list: some View {
        List {
            if let progress = app.updater.progress, progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                    Text("Checking \(progress.done) of \(progress.total)").font(.caption).foregroundStyle(.secondary)
                }
                .listRowSeparator(.hidden)
            }
            ForEach(Feed.updates(items ?? []), id: \.day) { day in
                Section {
                    ForEach(day.items) { group in
                        row(group)
                        if expanded.contains(group.id) { ForEach(group.items) { chapterRow($0) } }
                    }
                } header: { RowHeading(dayTitle(day.day, relative: app.preferences.relativeDates)) }
            }
        }
        .listStyle(.plain)
        .refreshable { await app.updater.run() }
    }

    private func row(_ group: UpdateGroup) -> some View {
        let isExpanded = expanded.contains(group.id), count = group.items.count
        let isRead = group.items.allSatisfy(\.chapter.isRead)
        return FeedRow(manga: group.manga, isDimmed: isRead) {
            // The earliest one, so nothing gets skipped.
            read(group.items.last { !$0.chapter.isRead } ?? group.items[0])
        } detail: {
            Text(count > 1 ? span(group.items) : group.items[0].chapter.name)
        } extra: {
            if count > 1 {
                Button { withAnimation(.snappy) { if isExpanded { expanded.remove(group.id) } else { expanded.insert(group.id) } } } label: {
                    HStack(spacing: 5) {
                        Text("\(count) new chapters")
                        Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tint)
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.tint.opacity(0.14), in: .capsule)
                    .padding(.vertical, 5).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint(isExpanded ? "Hides them" : "Shows them")
            }
        } trailing: { DownloadButton(items: group.items) }
        .swipeActions(edge: .leading) {
            Button(isRead ? "Unread" : "Read", systemImage: isRead ? "circle" : "checkmark") {
                Task { await app.setRead(!isRead, group.items.map(\.chapter), in: group.manga) }
            }.tint(.blue)
        }
    }

    private func chapterRow(_ item: FeedItem) -> some View {
        HStack(spacing: 8) {
            Button { read(item) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.chapter.name)
                    if let caption = item.chapter.subtitle ?? item.chapter.scanGroup { Text(caption).font(.footnote).foregroundStyle(.secondary) }
                }
                .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            DownloadButton(items: [item])
        }
        .opacity(item.chapter.isRead ? 0.5 : 1)
        .padding(.leading, FeedMetrics.coverWidth + 14)
    }

    private func span(_ items: [FeedItem]) -> String {
        let numbers = items.compactMap(\.chapter.number)
        guard let low = numbers.min(), let high = numbers.max(), low < high else { return items[0].chapter.name }
        let style = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...3))
        return "Chapters \(low.formatted(style))–\(high.formatted(style))"
    }

    private func read(_ item: FeedItem) {
        if let url = item.chapter.externalURL { openURL(url) } else { reading = ReaderRequest(manga: item.manga, chapterID: item.chapter.id) }
    }

    private func markAllRead() async {
        for (_, items) in Dictionary(grouping: (items ?? []).filter { !$0.chapter.isRead }, by: \.manga.id) {
            await app.setRead(true, items.map(\.chapter), in: items[0].manga)
        }
    }
}

enum FeedMetrics { static let coverWidth: CGFloat = 58 }

/// The cover opens the manga; the rest of the row opens the chapter.
struct FeedRow<Detail: View, Extra: View, Trailing: View>: View {
    @Environment(\.navigate) private var navigate
    let manga: Manga
    var isDimmed = false
    let read: () -> Void
    @ViewBuilder let detail: Detail
    @ViewBuilder let extra: Extra
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Button { navigate.open(MangaRoute(manga)) } label: {
                CoverView(cover: manga.cover, source: manga.source, width: FeedMetrics.coverWidth, cornerRadius: 8).frame(width: FeedMetrics.coverWidth)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Open \(manga.title)")
            VStack(alignment: .leading, spacing: 0) {
                Button(action: read) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(manga.title).font(.body.weight(.semibold))
                        detail.font(.subheadline).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).contentShape(.rect)
                }
                .buttonStyle(.plain)
                extra
            }
            trailing
        }
        .opacity(isDimmed ? 0.5 : 1)
        .padding(.vertical, 5)
        .alignmentGuide(.listRowSeparatorLeading) { _ in FeedMetrics.coverWidth + 14 }
    }
}

/// Saves chapters, and shows how that's going.
struct DownloadButton: View {
    @Environment(AppModel.self) private var app
    let items: [FeedItem]

    var body: some View {
        let waiting = items.filter { ($0.download == nil || $0.download?.state == .failed) && $0.chapter.externalURL == nil && !$0.chapter.isOwnFile }
        if waiting.isEmpty {
            DownloadMark(download: (items.first { $0.download?.state != .done } ?? items[0]).download).frame(width: 44, height: 44)
        } else {
            RowButton(title: items.count > 1 ? "Download \(waiting.count) chapters" : "Download", symbol: "arrow.down.circle") {
                app.haptic()
                Task { await app.downloads.add(waiting.reversed().map(\.chapter)) }
            }
        }
    }
}
