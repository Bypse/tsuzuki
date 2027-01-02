import Foundation
import SourceKit
import UniformTypeIdentifiers

/// Comics in the Manga folder, which the Files app shows under Tsuzuki. Each folder in it is one series.
struct LocalSource: MangaSource {
    static let scheme = "local"
    static var defaultFolder: URL { .documentsDirectory.appending(path: "Manga") }

    let id = SourceID.files
    let kind = SourceKind.files
    let name = "My Files"
    let supportsLatest = false
    let root: URL

    init(root: URL = Self.defaultFolder) { self.root = root }

    func browse(_ listing: Listing, page: Int) async throws -> MangaPage { MangaPage(items: page > 0 ? [] : series(), hasMore: false) }

    func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        MangaPage(items: page > 0 ? [] : series().filter { query.isEmpty || $0.title.localizedStandardContains(query) }, hasMore: false)
    }

    func details(mangaID: String) async throws -> MangaDetails {
        let chapters = Self.books(in: mangaID, root: root)
        guard let first = chapters.first else { throw Self.missing }
        let info = (try? ComicBook(file(first)))?.info ?? .init()
        return MangaDetails(summary: summary(mangaID, chapters), synopsis: info.summary, authors: info.writers, artists: info.artists,
                            genres: info.genres, suggestedDirection: info.direction)
    }

    func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let books = Self.books(in: mangaID, root: root)
        guard !books.isEmpty else { throw Self.missing }
        return Self.chapters(books, in: mangaID) { stamp($0).date }
    }

    func pages(chapterID: String) async throws -> [ImageRef] {
        let count = try ComicBook(file(chapterID)).count
        guard count > 0 else { throw SourceError.service("There are no pictures in this file.") }
        let stamp = stamp(chapterID).text
        return (0..<count).map { Self.page($0, of: chapterID, stamp: stamp, chapterID: chapterID) }
    }

    func imageData(_ image: ImageRef) async throws -> Data {
        guard let parts = URLComponents(url: image.url, resolvingAgainstBaseURL: false),
              let index = parts.queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init) else { throw SourceError.notFound }
        return try ComicBook(file(String(parts.path.dropFirst()))).page(index)
    }

    // MARK: Folder

    private static let missing = SourceError.service("The files for this manga are no longer on your device.")

    private func series() -> [MangaSummary] {
        Self.children(root).compactMap { name in
            let books = Self.books(in: name, root: root)
            return books.isEmpty ? nil : summary(name, books)
        }
    }

    func summary(_ mangaID: String, _ books: [String]? = nil) -> MangaSummary {
        let first = (books ?? Self.books(in: mangaID, root: root)).first
        return MangaSummary(id: mangaID, title: Self.title(mangaID), cover: first.map { Self.page(0, of: $0, stamp: stamp($0).text, chapterID: nil) })
    }

    /// A file's path inside the folder. Anything pointing outside of it is refused.
    func file(_ path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else { throw SourceError.notFound }
        return root.appending(path: path)
    }

    /// Changes whenever the file does, so old pages aren't shown for a replaced file.
    private func stamp(_ path: String) -> (text: String, date: Date?) {
        guard let url = try? file(path), let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return ("s", nil) }
        return ("s\(Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0))-\(values.fileSize ?? 0)", values.contentModificationDate)
    }

    private static func page(_ index: Int, of path: String, stamp: String, chapterID: String?) -> ImageRef {
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.path) = (scheme, stamp, "/" + path)
        parts.queryItems = [URLQueryItem(name: "page", value: "\(index)")]
        return ImageRef(url: parts.url ?? URL(filePath: "/"), chapterID: chapterID, index: index)
    }

    private static func children(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }.sorted(by: ComicBook.inOrder)
    }

    static func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

    /// Every chapter at or below a path, in reading order.
    static func books(in path: String, root: URL, depth: Int = 0) -> [String] {
        guard !path.split(separator: "/").contains("..") else { return [] }
        let url = root.appending(path: path)
        guard isFolder(url) else { return ComicBook.bookTypes.contains(url.pathExtension.lowercased()) && FileManager.default.fileExists(atPath: url.path) ? [path] : [] }
        guard depth < 6 else { return [] }
        let names = children(url)
        return (names.contains(where: ComicBook.isImage) ? [path] : []) + names.flatMap { books(in: path + "/" + $0, root: root, depth: depth + 1) }
    }

    static func title(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return ComicBook.bookTypes.contains((name as NSString).pathExtension.lowercased()) ? (name as NSString).deletingPathExtension : name
    }

    /// Chapters, newest first. Numbers are only used if they tell every chapter apart.
    static func chapters(_ books: [String], in mangaID: String, date: (String) -> Date? = { _ in nil }) -> [ChapterInfo] {
        let names = books.map { book -> String in
            guard book != mangaID else { return title(book) }
            // Folders in between, such as "Volume 2", are part of the name.
            return String(book.dropFirst(mangaID.count + 1)).split(separator: "/").map { title(String($0)) }.joined(separator: " ")
        }
        let parsed = names.map(ComicFileName.init)
        var numbers = parsed.map(\.chapter)
        if books.count > 1, parsed.allSatisfy({ $0.chapter == nil }), parsed.allSatisfy({ $0.trailingNumber != nil }) { numbers = parsed.map(\.trailingNumber) }
        let known = numbers.compactMap(\.self)
        let isClear = known.count == books.count && Set(known).count == known.count
        let result = zip(books, zip(names, zip(parsed, numbers))).map { book, item in
            ChapterInfo(id: book, mangaID: mangaID, title: isClear ? item.1.0.title : item.0, number: isClear ? item.1.1 : nil, volume: item.1.0.volume, date: date(book))
        }
        return isClear ? result.sorted { ($0.number ?? 0) > ($1.number ?? 0) } : result.reversed()
    }
}

/// Copies comics into the Manga folder.
enum FileImport {
    struct Result: Sendable {
        var mangaID: String
        var added = 0
        /// Files that are there already.
        var known = 0
        var problems: [String] = []
    }

    static var types: [UTType] {
        [.zip, .pdf, .folder] + UTType.types(tag: "cbz", tagClass: .filenameExtension, conformingTo: nil)
    }

    /// A name that works as a folder.
    static func folderName(_ name: String) -> String {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = String(clean.drop { $0 == "." }.prefix(120)).trimmingCharacters(in: .whitespaces)
        return visible.isEmpty ? "Untitled" : visible
    }

    static func suggestedName(_ urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        let name = first.hasDirectoryPath ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        return first.hasDirectoryPath && urls.count == 1 ? name : ComicFileName(name).series
    }

    nonisolated static func add(_ urls: [URL], to series: String, root: URL) async -> Result {
        let folder = folderName(series)
        var result = Result(mangaID: folder)
        for url in urls {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            var failure: NSError?
            // Waits for files that are still in iCloud.
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { source in
                copy(source, into: root.appending(path: folder), &result)
            }
            if let failure { result.problems.append("\(url.lastPathComponent): \(failure.localizedDescription)") }
            // Other apps hand over a copy, which would otherwise stay behind.
            if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
        }
        return result
    }

    private static func copy(_ source: URL, into folder: URL, _ result: inout Result) {
        let parent = source.deletingLastPathComponent(), name = source.lastPathComponent
        // A folder can be one chapter of pictures, or a series with a chapter in each file.
        let books = LocalSource.isFolder(source) ? LocalSource.books(in: name, root: parent) : [name]
        if books.isEmpty { result.problems.append("\(name): there are no comics or pictures in it.") }
        for book in books {
            let from = parent.appending(path: book)
            let inside = book == name ? name : String(book.dropFirst(name.count + 1))
            do {
                guard try ComicBook(from).count > 0 else { throw SourceError.service("there are no pictures in it.") }
                var to = folder.appending(path: inside)
                guard to.standardizedFileURL != from.standardizedFileURL else { result.known += 1; continue }
                var copy = 2
                while FileManager.default.fileExists(atPath: to.path) {
                    if FileManager.default.contentsEqual(atPath: from.path, andPath: to.path) { break }
                    let base = (inside as NSString).deletingPathExtension, type = (inside as NSString).pathExtension
                    to = folder.appending(path: "\(base) (\(copy))" + (type.isEmpty ? "" : ".\(type)"))
                    copy += 1
                }
                guard !FileManager.default.fileExists(atPath: to.path) else { result.known += 1; continue }
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Copied under a hidden name first, so a copy that's cut short never looks finished.
                let partial = to.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: partial) }
                try FileManager.default.copyItem(at: from, to: partial)
                if LocalSource.isFolder(partial) { try keepOnlyPictures(partial, as: to) } else { try FileManager.default.moveItem(at: partial, to: to) }
                result.added += 1
            } catch { result.problems.append("\((book as NSString).lastPathComponent): \(error.explanation)") }
        }
    }

    /// A folder of pictures may hold other folders, which are chapters of their own and copied separately.
    private static func keepOnlyPictures(_ folder: URL, as target: URL) throws {
        for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        where LocalSource.isFolder(child) || ComicBook.bookTypes.contains(child.pathExtension.lowercased()) {
            try FileManager.default.removeItem(at: child)
        }
        try FileManager.default.moveItem(at: folder, to: target)
    }
}
