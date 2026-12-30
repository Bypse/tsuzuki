import Charts
import LibraryKit
import SwiftUI

struct HistoryScreen: View {
    @Environment(AppModel.self) private var app
    @State private var items: [FeedItem]?
    @State private var reading: ReaderRequest?
    @State private var confirmsClear = false

    var body: some View {
        MangaStack {
            Group {
                if let items, items.isEmpty {
                    ContentUnavailableView("Nothing read yet", systemImage: "clock",
                                           description: Text("Chapters you open appear here, so you can pick up where you left off."))
                } else {
                    List {
                        ForEach(byDay(items ?? []) { $0.chapter.readAt }, id: \.day) { group in
                            Section(dayTitle(group.day)) {
                                ForEach(group.items) { item in
                                    FeedRow(item: item, caption: caption(item)) { resume(item) }
                                        .swipeActions {
                                            Button("Remove", systemImage: "trash", role: .destructive) {
                                                Task { try? await app.store.clearHistory(manga: [item.manga.id]) }
                                            }
                                        }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem { NavigationLink { StatsScreen() } label: { Label("Statistics", systemImage: "chart.bar.fill") } }
                ToolbarItem {
                    Button("Clear History", systemImage: "trash") { confirmsClear = true }.disabled(items?.isEmpty != false)
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { Task { try? await app.store.clearHistory() } }
            } message: { Text("This also resets your statistics. Read marks and saved pages are kept.") }
            .themedBackground()
        }
        .observing($items) { try LibraryStore.history($0) }
        .fullScreenCover(item: $reading) { ReaderScreen(request: $0).environment(app) }
    }

    private func caption(_ item: FeedItem) -> String {
        let chapter = item.chapter
        let place = chapter.isStarted ? "page \(chapter.lastPage + 1)" + (chapter.pageCount.map { " of \($0)" } ?? "") : chapter.isRead ? "finished" : nil
        return [chapter.name, place, chapter.readAt?.formatted(date: .omitted, time: .shortened)].compactMap(\.self).joined(separator: " · ")
    }

    /// Continues with the next chapter when the last one was finished.
    private func resume(_ item: FeedItem) {
        Task {
            let id = item.manga.id
            let chapters = ((try? await app.store.read { try LibraryStore.chapters($0, of: id) }) ?? []).map(\.chapter)
            let next = item.chapter.isRead && !item.chapter.isStarted ? LibraryStore.resumeChapter(in: chapters) : nil
            reading = ReaderRequest(manga: item.manga, chapterID: (next ?? item.chapter).id)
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
        .navigationTitle("Statistics")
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
