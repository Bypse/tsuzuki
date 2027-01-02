import LibraryKit
import SwiftUI

/// What can be done with one page: mark it, save it, share it, or make it the cover.
struct PageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: ReaderModel
    let chosen: ReaderModel.ChosenPage

    private enum Step { case saving, saved, covering, covered }

    @State private var data: Data?
    @State private var file: URL?
    @State private var step: Step?
    @State private var problem: String?

    var body: some View {
        let isMarked = model.isBookmarked(chosen.page, in: chosen.chapterID)
        NavigationStack {
            Form {
                Section {
                    Button(isMarked ? "Remove Page Bookmark" : "Bookmark This Page", systemImage: isMarked ? "bookmark.slash" : "bookmark") {
                        model.toggleBookmark(chosen.page, in: chosen.chapterID)
                        dismiss()
                    }
                }
                Section {
                    Button(step == .saved ? "Saved to Photos" : "Save to Photos", systemImage: step == .saved ? "checkmark" : "photo.badge.arrow.down", action: save)
                        .disabled(file == nil || step != nil)
                    if let file {
                        ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
                    } else {
                        Label("Share", systemImage: "square.and.arrow.up").foregroundStyle(.secondary)
                    }
                    Button(step == .covered ? "Cover Changed" : "Use as Cover", systemImage: step == .covered ? "checkmark" : "book.closed", action: useAsCover)
                        .disabled(data == nil || step != nil)
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) } else {
                        Text("You can go back to the original cover from the menu on the manga's page.")
                    }
                }
            }
            .navigationTitle("Page \(chosen.page + 1)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task { await load() }
    }

    private func load() async {
        guard let ref = model.pageImage(chosen.page, in: chosen.chapterID) else { return }
        let name = [model.manga.title, model.chapter(chosen.chapterID)?.name, "Page \(chosen.page + 1)"].compactMap(\.self).joined(separator: ", ")
        do {
            let loaded = try await model.app.images.data(ref, from: model.app.source(model.manga.source))
            file = try await Task.detached { try PageExport.file(loaded, named: name) }.value
            data = loaded
        } catch { if !error.isCancellation { problem = error.explanation } }
    }

    private func save() {
        guard let file else { return }
        run(.saving, then: .saved) { try await PageExport.saveToPhotos(file) }
    }

    private func useAsCover() {
        guard let data else { return }
        let (app, manga, y) = (model.app, model.manga, chosen.y)
        run(.covering, then: .covered) { try await app.setCover(data, around: y, for: manga) }
    }

    private func run(_ start: Step, then end: Step, _ work: @escaping @MainActor () async throws -> Void) {
        step = start
        problem = nil
        Task {
            do {
                try await work()
                step = end
                model.app.haptic()
                AccessibilityNotification.Announcement(end == .saved ? "Saved to Photos" : "Cover changed").post()
                try? await Task.sleep(for: .seconds(1))
                dismiss()
            } catch {
                step = nil
                problem = error.explanation
            }
        }
    }
}
