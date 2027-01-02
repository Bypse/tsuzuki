import CryptoKit
import Foundation
import LibraryKit
import Network
import Observation
import SourceKit
import UIKit

/// Saves chapters for offline reading, one chapter at a time.
@MainActor @Observable
final class Downloader {
    /// Kept on purpose: there is one of each for as long as the app runs.
    private let app: AppModel
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var current: (id: String, task: Task<Void, any Error>)?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var isOnline = true
    @ObservationIgnored private var isExpensive = false
    @ObservationIgnored private let root: URL

    private(set) var isPaused = false
    /// Waiting for Wi-Fi, because of the setting.
    private(set) var isWaitingForWiFi = false

    init(app: AppModel, root: URL = .applicationSupportDirectory.appending(path: "Downloads")) {
        self.app = app
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Chapters can be fetched again, so they don't belong in device backups.
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        monitor.pathUpdateHandler = { path in
            let (online, expensive) = (path.status == .satisfied, path.isExpensive)
            Task { @MainActor [weak self] in
                self?.isOnline = online
                self?.isExpensive = expensive
                self?.resume()
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    // MARK: Files

    private func folder(_ chapterID: String) -> URL {
        root.appending(path: SHA256.hash(data: Data(chapterID.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    /// The saved pages, or nil unless every page is there.
    func savedPages(_ chapter: Chapter) -> [ImageRef]? {
        let folder = folder(chapter.id)
        guard let text = try? String(contentsOf: folder.appending(path: "complete"), encoding: .utf8), let count = Int(text), count > 0 else { return nil }
        let pages = (0..<count).map { folder.appending(path: "\($0)") }
        guard pages.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return pages.enumerated().map { ImageRef(url: $1, chapterID: chapter.id, index: $0) }
    }

    // MARK: Queue

    func add(_ chapters: [Chapter]) async {
        do {
            try await app.store.enqueue(chapters.map(\.id))
            isPaused = false
            resume()
        } catch { app.show(error) }
    }

    /// Queues chapters without restarting downloads someone paused, or retrying ones that failed.
    func addQuietly(_ chapters: [Chapter]) async {
        let ids = chapters.map(\.id)
        let known = (try? await app.store.read { db in try Set(ids.filter { try Download.fetchOne(db, key: $0) != nil }) }) ?? Set(ids)
        let new = ids.filter { !known.contains($0) }
        guard !new.isEmpty else { return }
        try? await app.store.enqueue(new)
        resume()
    }

    func remove(_ chapters: [Chapter]) async {
        do {
            let ids = chapters.map(\.id)
            if let current, ids.contains(current.id) { current.task.cancel() }
            try await app.store.removeDownloads(ids)
            for id in ids { try? FileManager.default.removeItem(at: folder(id)) }
        } catch { app.show(error) }
    }

    func pause() {
        isPaused = true
        current?.task.cancel()
    }

    func resumeAll() {
        isPaused = false
        resume()
    }

    func resume() {
        guard worker == nil, !isPaused else { return }
        isWaitingForWiFi = isOnline && isExpensive && app.preferences.downloadsOnWiFiOnly
        guard isOnline, !isWaitingForWiFi else { return }
        worker = Task {
            // Gives the chapter in progress a chance to finish if the app goes to the background.
            var token = UIBackgroundTaskIdentifier.invalid
            token = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated {
                    self?.current?.task.cancel()
                    UIApplication.shared.endBackgroundTask(token)
                    token = .invalid
                }
            }
            await run()
            if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
            worker = nil
        }
    }

    private func run() async {
        while !isPaused, isOnline, !(isExpensive && app.preferences.downloadsOnWiFiOnly) {
            guard let next = try? await app.store.startNextDownload() else { return }
            let id = next.chapterID
            let task = Task { try await download(id) }
            current = (id, task)
            do {
                try await task.value
            } catch {
                // Finished pages stay on disk, so trying again carries on from there.
                let interrupted = error.isCancellation || (error as? URLError)?.code == .notConnectedToInternet
                let message = error.explanation
                let exists = (try? await app.store.updateDownload(id) {
                    $0.state = interrupted ? .queued : .failed
                    $0.error = interrupted ? nil : message
                }) ?? false
                if !exists { try? FileManager.default.removeItem(at: folder(id)) }
                if interrupted, exists { current = nil; return }
            }
            current = nil
        }
    }

    private func download(_ id: String) async throws {
        let store = app.store
        guard let chapter = try await store.read({ try Chapter.fetchOne($0, key: id) }), let manga = try await store.manga(chapter.mangaID),
              let source = app.source(manga.source) else { throw SourceError.service("The source for this manga is no longer set up.") }
        let folder = folder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pages = try await source.pages(chapterID: chapter.remoteID)
        try await store.updateDownload(id) { $0.totalPages = pages.count }
        var finished = 0, bytes = 0
        try await withThrowingTaskGroup(of: Int.self) { group in
            var waiting = pages.enumerated().makeIterator()
            func startNext() {
                guard let (index, page) = waiting.next() else { return }
                let file = folder.appending(path: "\(index)")
                group.addTask {
                    if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 { return size }
                    let data = try await source.imageData(page)
                    guard !data.isEmpty else { throw SourceError.badResponse }
                    try data.write(to: file, options: .atomic)
                    return data.count
                }
            }
            for _ in 0..<3 { startNext() }
            while let size = try await group.next() {
                finished += 1
                bytes += size
                let (done, total) = (finished, bytes)
                guard try await store.updateDownload(id, { $0.finishedPages = done; $0.bytes = total }) else { throw CancellationError() }
                startNext()
            }
        }
        try Task.checkCancellation()
        guard !pages.isEmpty else { throw SourceError.notFound }
        try "\(pages.count)".write(to: folder.appending(path: "complete"), atomically: true, encoding: .utf8)
        try await store.updateDownload(id) { $0.state = .done; $0.error = nil }
    }
}
