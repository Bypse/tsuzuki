import BackgroundTasks
import Foundation
import LibraryKit
import Observation
import SourceKit
import UserNotifications

/// Looks for new chapters, on request and occasionally in the background.
@MainActor @Observable
final class LibraryUpdater {
    static let taskID = "app.tsuzuki.refresh"

    private unowned let app: AppModel
    private(set) var progress: (done: Int, total: Int)?
    var isRunning: Bool { progress != nil }

    init(app: AppModel) { self.app = app }

    struct Result: Sendable {
        var chapters = 0
        var titles: [String] = []
        var failures = 0
    }

    @discardableResult
    func run(quietly: Bool = false) async -> Result {
        guard progress == nil else { return Result() }
        progress = (0, 0)
        defer { progress = nil }
        guard var library = try? await app.store.read({ try LibraryStore.library($0) }).map(\.manga) else { return Result() }
        // Least recently checked first, so an interrupted background run still gets around to everything.
        library.sort { ($0.refreshedAt ?? .distantPast) < ($1.refreshedAt ?? .distantPast) }
        progress = (0, library.count)
        var result = Result()
        for manga in library {
            guard !Task.isCancelled else { break }
            if let source = app.source(manga.source) {
                do {
                    let chapters = try await source.chapters(mangaID: manga.remoteID)
                    let found = try await app.store.refresh(manga.id, details: nil, chapters: chapters)
                    if !found.isEmpty {
                        result.chapters += found.count
                        result.titles.append(manga.title)
                        if app.preferences.downloadsNewChapters { await app.downloads.add(found) }
                    }
                } catch {
                    if error.isCancellation { break }
                    result.failures += 1
                }
            } else { result.failures += 1 }
            progress = ((progress?.done ?? 0) + 1, library.count)
        }
        if !quietly, !Task.isCancelled {
            if result.failures > 0 {
                app.show("\(result.failures) of \(library.count) titles couldn't be checked.", symbol: "exclamationmark.triangle.fill")
            } else if result.chapters == 0 {
                app.show("You're up to date.")
            }
        }
        return result
    }

    // MARK: Background

    func schedule() {
        guard app.preferences.refreshesInBackground else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func runInBackground() async {
        schedule()
        guard app.preferences.refreshesInBackground else { return }
        let result = await run(quietly: true)
        await app.syncProgress()
        guard result.chapters > 0, app.preferences.notifiesAboutUpdates else { return }
        let content = UNMutableNotificationContent()
        content.title = result.chapters == 1 ? "1 new chapter" : "\(result.chapters) new chapters"
        // Titles stay hidden when the app is locked.
        content.body = app.preferences.appLock ? "Open Tsuzuki to see what's new." : result.titles.prefix(4).joined(separator: ", ")
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "updates", content: content, trigger: nil))
    }

    static func requestNotifications() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}
