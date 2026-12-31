import Foundation
import LibraryKit

/// Backups the app makes by itself, in the folder the Files app shows for Tsuzuki.
@MainActor
enum AutomaticBackup {
    static var folder: URL { .documentsDirectory.appending(path: "Backups") }

    private static var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    static func files() -> [(url: URL, date: Date)] {
        BackupSchedule.automatic(names).map { name in
            let url = folder.appending(path: name)
            return (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
    }

    static func runIfDue(_ app: AppModel) async {
        guard !DemoFlag.isOn, app.preferences.backups.isDue(last: files().first?.date) else { return }
        do { try await run(app) } catch { app.show("The automatic backup didn't work: \(error.explanation)", symbol: "exclamationmark.triangle.fill") }
    }

    /// Returns false when there's nothing worth saving.
    @discardableResult
    static func run(_ app: AppModel) async throws -> Bool {
        let backup = try await app.store.makeBackup(settings: JSONEncoder().encode(app.preferences))
        // An empty library must not push good backups out.
        guard !backup.manga.isEmpty else { return false }
        let url = folder.appending(path: BackupSchedule.fileName(Date()))
        try await Task.detached(priority: .utility) {
            let data = try backup.encoded()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }.value
        for name in BackupSchedule.expired(names) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        return true
    }
}

/// Whether this is a test run with invented data.
enum DemoFlag {
    static var isOn: Bool {
        #if DEBUG
        DemoMode.isOn
        #else
        false
        #endif
    }
}
