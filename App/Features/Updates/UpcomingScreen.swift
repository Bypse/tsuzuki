import LibraryKit
import SwiftUI

/// When the next chapters should arrive, going by how often each manga has updated.
struct UpcomingScreen: View {
    @Environment(AppModel.self) private var app
    @State private var releases: [UpcomingRelease]?
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var day: Date?

    private var calendar: Calendar { .current }
    private var byDay: [Date: [UpcomingRelease]] { Dictionary(grouping: releases ?? []) { calendar.startOfDay(for: $0.date) } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                monthView
                if releases?.isEmpty == true {
                    ContentUnavailableView("Nothing to predict yet", systemImage: "calendar",
                                           description: Text("Manga in your library appear here once they have a steady release pattern."))
                } else {
                    ForEach(byDay.keys.sorted().filter { day == nil || $0 == day }, id: \.self) { date in
                        RowHeading(dayTitle(date, relative: app.preferences.relativeDates))
                        ForEach(byDay[date] ?? []) { row($0) }
                    }
                    if let day, byDay[day] == nil { Text("Nothing expected on this day.").foregroundStyle(.secondary) }
                    Text("These are estimates from past release dates, not announcements. Finished series and ones without a steady pattern aren't shown.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(16).frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .navigationTitle("Upcoming").navigationBarTitleDisplayMode(.inline)
        .observing($releases) { try LibraryStore.upcoming($0) }
        .themedBackground()
    }

    private var monthView: some View {
        let days = Self.grid(for: month, calendar: calendar), today = calendar.startOfDay(for: Date()), counts = byDay
        return VStack(spacing: 12) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                RowButton(title: "Previous Month", symbol: "chevron.left") { move(-1) }.disabled(month <= today)
                RowButton(title: "Next Month", symbol: "chevron.right") { move(1) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                ForEach(Self.weekdays(calendar), id: \.offset) { Text($0.element).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true) }
                ForEach(days.indices, id: \.self) { index in
                    if let date = days[index] { cell(date, count: counts[date]?.count ?? 0, isToday: date == today) } else { Color.clear.frame(height: 44) }
                }
            }
        }
        .padding(16).background(.fill.quaternary, in: .rect(cornerRadius: 24, style: .continuous))
    }

    private func cell(_ date: Date, count: Int, isToday: Bool) -> some View {
        let isChosen = day == date
        return Button { withAnimation(.snappy) { day = isChosen ? nil : date } } label: {
            VStack(spacing: 3) {
                Text("\(calendar.component(.day, from: date))").font(.callout.weight(isToday ? .bold : .regular)).monospacedDigit()
                    .foregroundStyle(isChosen ? AnyShapeStyle(.background) : isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                HStack(spacing: 3) { ForEach(0..<min(3, count), id: \.self) { _ in Circle().frame(width: 5, height: 5) } }
                    .foregroundStyle(isChosen ? AnyShapeStyle(.background) : AnyShapeStyle(.tint)).frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background { if isChosen { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.tint) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(count == 0 ? "Nothing expected" : "\(count) expected")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func row(_ release: UpcomingRelease) -> some View {
        MangaLink(route: MangaRoute(release.manga)) {
            HStack(spacing: 14) {
                CoverView(cover: release.manga.cover, source: release.manga.source, width: FeedMetrics.coverWidth, cornerRadius: 8).frame(width: FeedMetrics.coverWidth)
                VStack(alignment: .leading, spacing: 4) {
                    Text(release.manga.title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(release.interval == 1 ? "Usually every day" : "Usually every \(release.interval) days").font(.subheadline).foregroundStyle(.secondary)
                    if release.isLate { Text("Expected any time now").font(.footnote.weight(.semibold)).foregroundStyle(.tint) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
    }

    private func move(_ months: Int) {
        guard let next = calendar.date(byAdding: .month, value: months, to: month) else { return }
        withAnimation(.snappy) { month = next; day = nil }
    }

    /// Days of the month in order, with gaps so that the first falls under its weekday.
    nonisolated static func grid(for month: Date, calendar: Calendar) -> [Date?] {
        guard let count = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let gap = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: gap) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month) }
    }

    private static func weekdays(_ calendar: Calendar) -> [(offset: Int, element: String)] {
        let names = calendar.veryShortStandaloneWeekdaySymbols, first = calendar.firstWeekday - 1
        return Array((names[first...] + names[..<first]).enumerated())
    }
}
