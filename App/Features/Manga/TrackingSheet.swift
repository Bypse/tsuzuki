import LibraryKit
import SwiftUI

struct TrackingSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let manga: Manga
    @State private var query = ""
    @State private var results: [AniList.Media]?
    @State private var problem: (any Error)?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if !app.tracker.isSignedIn {
                    ContentUnavailableView {
                        Label("AniList isn't connected", systemImage: "chart.line.uptrend.xyaxis")
                    } description: { Text("Sign in to update your AniList progress as you read.") } actions: {
                        NavigationLink("Set Up AniList") { AniListScreen() }.buttonStyle(.glassProminent)
                    }
                } else if let problem { ProblemView(error: problem) { self.problem = nil; attempt += 1 } } else if let results { list(results) } else {
                    ProgressView()
                }
            }
            .navigationTitle("Track on AniList").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .task(id: attempt) {
            guard app.tracker.isSignedIn else { return }
            if query.isEmpty { query = manga.title }
            do { results = try await app.tracker.search(query) } catch { if !error.isCancellation { problem = error } }
        }
    }

    private func list(_ results: [AniList.Media]) -> some View {
        List {
            if manga.trackerID != nil {
                Button("Stop Tracking", role: .destructive) { link(nil) }
            }
            ForEach(results) { media in
                Button { link(media.id) } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: media.cover) { $0.resizable().scaledToFill() } placeholder: { Rectangle().fill(.fill.tertiary) }
                            .frame(width: 44, height: 64).clipShape(.rect(cornerRadius: 7))
                        VStack(alignment: .leading) {
                            Text(media.title).foregroundStyle(Color.primary)
                            Text([media.year.map(String.init), media.chapters.map { "\($0) chapters" }].compactMap(\.self).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if media.id == manga.trackerID { Image(systemName: "checkmark.circle.fill") }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search AniList")
        .onSubmit(of: .search) { attempt += 1 }
        .overlay { if results.isEmpty { ContentUnavailableView.search(text: query) } }
    }

    private func link(_ id: Int?) {
        Task {
            do {
                guard var current = try await app.store.manga(manga.id) else { return }
                current.trackerID = id
                try await app.store.update(current)
                dismiss()
            } catch { app.show(error) }
        }
    }
}
