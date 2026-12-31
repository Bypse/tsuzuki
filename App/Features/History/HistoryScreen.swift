import Charts
import LibraryKit
import SwiftUI

struct HistoryScreen: View {
    @Environment(AppModel.self) private var app
    @State private var items: [FeedItem]?
    @State private var times: [String: Double] = [:]
    @State private var query = ""
    @State private var isSearching = false
    @State private var reading: ReaderRequest?
    @State private var confirmsClear = false

    private var shown: [FeedItem] {
        let text = query.trimmingCharacters(in: .whitespaces)
        return (items ?? []).filter { text.isEmpty || $0.manga.title.localizedStandardContains(text) }
    }

    var body: some View {
        @Bindable var app = app
        MangaStack {
            Group {
                if let items, items.isEmpty {
                    ContentUnavailableView("Nothing read yet", systemImage: "clock",
                                           description: Text("Chapters you open appear here, so you can pick up where you left off."))
                } else if items != nil, shown.isEmpty { ContentUnavailableView.search(text: query) } else { list }
            }
            .searchField($query, isShown: $isSearching, prompt: "Search history")
            .mainHeader("History")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(app.preferences.incognito ? "Turn Off Incognito" : "Turn On Incognito", systemImage: "eyeglasses") {
                        app.preferences.incognito.toggle()
                        app.haptic()
                        app.show(app.preferences.incognito ? "Incognito is on. Reading isn't saved." : "Incognito is off.", symbol: "eyeglasses")
                    }
                    .tint(app.preferences.incognito ? app.preferences.accent.color : .primary)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { Button("Search", systemImage: "magnifyingglass") { isSearching = true } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear History", systemImage: "trash") { confirmsClear = true }.disabled(items?.isEmpty != false)
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { Task { do { try await app.store.clearHistory() } catch { app.show(error) } } }
            } message: { Text("This also resets your reading insights and can't be undone. Read marks and saved pages are kept.") }
            .themedBackground()
        }
        .observing($items) { try LibraryStore.history($0) }
        .observing($times) { try LibraryStore.readingTimes($0) }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
    }

    private var list: some View {
        List {
            ForEach(Feed.byDay(shown) { $0.chapter.readAt }, id: \.day) { day in
                Section {
                    ForEach(day.items) { row($0) }
                } header: { RowHeading(dayTitle(day.day, relative: app.preferences.relativeDates)) }
            }
        }
        .listStyle(.plain)
    }

    private func row(_ item: FeedItem) -> some View {
        let chapter = item.chapter
        let done = chapter.isRead && !chapter.hasPlace ? 1 : Double(chapter.lastPage + 1) / Double(max(1, chapter.pageCount ?? 1))
        return FeedRow(manga: item.manga) { resume(item) } detail: {
            HStack(spacing: 7) {
                ProgressRing(value: done)
                Text([chapter.name, chapter.subtitle].compactMap(\.self).joined(separator: " · "))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chapter.name).accessibilityValue("\(Int(min(1, done) * 100)) percent read")
        } extra: {
            HStack(spacing: 6) {
                if let date = chapter.readAt { Text(date.formatted(date: .omitted, time: .shortened)) }
                if let seconds = times[item.manga.id], seconds >= 60 {
                    Text("·").accessibilityHidden(true)
                    Image(systemName: "book").imageScale(.small).accessibilityHidden(true)
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow))).accessibilityLabel("Time spent reading")
                        .accessibilityValue(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide)))
                }
            }
            .font(.footnote).foregroundStyle(.secondary).padding(.top, 1)
        } trailing: {
            RowButton(title: "Remove from History", symbol: "trash") { Task { await app.removeFromHistory(item.manga) } }
        }
    }

    /// Continues with the next chapter when the last one was finished.
    private func resume(_ item: FeedItem) {
        Task {
            let next = item.chapter.isRead && !item.chapter.hasPlace ? await app.resumeRequest(item.manga) : nil
            reading = next ?? ReaderRequest(manga: item.manga, chapterID: item.chapter.id)
        }
    }
}

struct StatsScreen: View {
    @State private var stats = ReadingStats()

    private var week: [(day: Date, minutes: Double)] {
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<14).reversed().compactMap { offset in
            Calendar.current.date(byAdding: .day, value: -offset, to: today).map { ($0, (stats.days[$0] ?? 0) / 60) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    tile("Current streak", stats.currentStreak == 1 ? "1 day" : "\(stats.currentStreak) days", "flame.fill")
                    tile("Longest streak", stats.longestStreak == 1 ? "1 day" : "\(stats.longestStreak) days", "trophy.fill")
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Minutes read, last 14 days").font(.headline)
                    Chart(week, id: \.day) { entry in
                        BarMark(x: .value("Day", entry.day, unit: .day), y: .value("Minutes", entry.minutes), width: .ratio(0.6))
                            .cornerRadius(4).foregroundStyle(.tint)
                            .accessibilityLabel(entry.day.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue("\(Int(entry.minutes)) minutes")
                    }
                    .chartXAxis { AxisMarks(values: .stride(by: .day, count: 3)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
                    .chartYScale(domain: 0...max(10, (week.map(\.minutes).max() ?? 0) * 1.1))
                    .frame(height: 190)
                }
                .padding(18).background(.fill.quaternary, in: .rect(cornerRadius: 20, style: .continuous))
                HStack(spacing: 14) {
                    tile("Time read", Duration.seconds(stats.seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow)), "clock.fill")
                    tile("Pages", stats.pages.formatted(), "doc.fill")
                }
                HStack(spacing: 14) {
                    tile("Chapters", stats.chapters.formatted(), "book.fill")
                    tile("Titles", stats.titles.formatted(), "books.vertical.fill")
                }
            }
            .padding(16).frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .navigationTitle("Reading Insights").navigationBarTitleDisplayMode(.inline)
        .observing($stats) { try LibraryStore.stats($0) }
        .themedBackground()
    }

    private func tile(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
            Text(value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(.fill.quaternary, in: .rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
