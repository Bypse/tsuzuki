import Foundation
import LibraryKit
import SourceKit
import Testing
import UIKit
@testable import Tsuzuki

/// Comics opened from files, and pages sent to other apps.
@Suite struct FileTests {
    let folder = URL.temporaryDirectory.appending(path: "FileTests-\(UUID().uuidString)")
    var root: URL { folder.appending(path: "Manga") }

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    private func picture(_ width: Int = 60, _ height: Int = 90, _ color: UIColor = .red) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.9) {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// Lets the system make a real ZIP file.
    private func zip(_ name: String, _ files: [String: Data], in parent: URL? = nil) throws -> URL {
        let source = folder.appending(path: UUID().uuidString)
        for (path, data) in files {
            let file = source.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        let target = (parent ?? folder).appending(path: name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var failure: NSError?
        var copyFailure: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .forUploading, error: &failure) {
            do { try FileManager.default.copyItem(at: $0, to: target) } catch { copyFailure = error }
        }
        if let problem = failure ?? copyFailure { throw problem }
        return target
    }

    @Test func zipFiles() throws {
        let text = Data(String(repeating: "Packed text gets smaller. ", count: 5000).utf8), image = picture()
        let url = try zip("a.cbz", ["10.jpg": image, "2.jpg": picture(50), "notes.txt": text, ".hidden.jpg": image, "more/ü 1.png": image])
        let archive = try ZipArchive(url: url)
        let notes = try #require(archive.entries.first { $0.name.hasSuffix("notes.txt") })
        #expect(try archive.contents(of: notes) == text)
        #expect(try Data(contentsOf: url).count < text.count / 2)
        let book = try ComicBook(url)
        #expect(book.count == 3)
        #expect(try book.page(0) == picture(50))
        #expect(try book.page(1) == image)
        #expect(throws: SourceError.notFound) { try book.page(3) }
    }

    @Test func damagedZipFiles() throws {
        #expect(throws: ZipArchive.Problem.damaged) { try ZipArchive(data: Data()) }
        #expect(throws: ZipArchive.Problem.damaged) { try ZipArchive(data: Data(repeating: 7, count: 100_000)) }
        let whole = try Data(contentsOf: zip("b.zip", ["1.jpg": picture(), "2.txt": Data(repeating: 65, count: 9000)]))
        // Nothing cut short or changed may crash; an error is fine.
        for length in stride(from: 0, to: whole.count, by: 7) { _ = try? ZipArchive(data: whole.prefix(length)) }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var broken = whole
            for _ in 0..<3 { broken[Int.random(in: 0..<broken.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            if let archive = try? ZipArchive(data: broken) { for entry in archive.entries { _ = try? archive.contents(of: entry) } }
        }
        // Positions count from the start, also for data cut out of something longer.
        let slice = (Data([1, 2, 3]) + whole).dropFirst(3)
        #expect(try ZipArchive(data: slice).entries.count == 2)
    }

    @Test func pdfFiles() throws {
        let url = folder.appending(path: "book.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { context in
            for color in [UIColor.red, .blue] {
                context.beginPage()
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 200)) // The top half.
            }
        }.write(to: url)
        let book = try ComicBook(url)
        #expect(book.count == 2)
        let image = try #require(UIImage(data: book.page(1))?.cgImage)
        #expect(image.width == 2000 && abs(image.height - 2667) <= 1)
        #expect(color(image, x: 0.5, y: 0.25) == [0, 0, 1] && color(image, x: 0.5, y: 0.75) == [1, 1, 1])
        try Data("no".utf8).write(to: url)
        #expect(throws: (any Error).self) { try ComicBook(url) }
    }

    /// Rounded to on and off, because JPEG changes colors slightly.
    private func color(_ image: CGImage, x: Double, y: Double) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let (width, height) = (Double(image.width), Double(image.height))
        context?.draw(image, in: CGRect(x: -width * x, y: -height * (1 - y), width: width, height: height))
        return pixel.prefix(3).map { $0 > 127 ? 1 : 0 }
    }

    @Test func seriesFolders() async throws {
        let info = Data("<?xml version=\"1.0\"?><ComicInfo><Writer>A, B</Writer><Summary>One &amp; two</Summary><Genre>Drama</Genre><Manga>YesAndRightToLeft</Manga></ComicInfo>".utf8)
        let series = root.appending(path: "My Series")
        for number in [1, 2, 10] { _ = try zip("ch \(number).cbz", ["1.jpg": picture(), "ComicInfo.xml": info], in: series) }
        try FileManager.default.createDirectory(at: series.appending(path: "ch 11"), withIntermediateDirectories: true)
        try picture().write(to: series.appending(path: "ch 11/1.jpg"))
        try Data("x".utf8).write(to: root.appending(path: "readme.txt"))
        _ = try zip("Loose #1?.cbz", ["1.jpg": picture()], in: root)
        let source = LocalSource(root: root)
        #expect(try await source.browse(.popular, page: 0).items.map(\.title) == ["Loose #1?", "My Series"])
        #expect(try await source.search("series", filters: [], page: 0).items.count == 1)
        let chapters = try await source.chapters(mangaID: "My Series")
        #expect(chapters.map(\.number) == [11, 10, 2, 1])
        let details = try await source.details(mangaID: "My Series")
        #expect(details.authors == ["A", "B"] && details.synopsis == "One & two" && details.genres == ["Drama"] && details.suggestedDirection == .rightToLeft)
        // Names with characters that mean something in addresses still open.
        for id in ["Loose #1?.cbz", "My Series/ch 11", "My Series/ch 2.cbz"] {
            let pages = try await source.pages(chapterID: id)
            #expect(pages.count == 1)
            #expect(try await source.imageData(pages[0]) == picture())
        }
        for bad in ["../secret.cbz", "My Series/../../x.cbz", "", "/etc"] { #expect(throws: SourceError.notFound) { try source.file(bad) } }
        await #expect(throws: (any Error).self) { try await source.chapters(mangaID: "Gone") }
    }

    @Test func chapterNumbers() {
        func numbers(_ names: [String]) -> [Double?] { LocalSource.chapters(names.map { "S/\($0)" }, in: "S").map(\.number) }
        #expect(numbers(["S 1.cbz", "S 2.cbz"]) == [2, 1])
        #expect(numbers(["Extra.cbz", "S 1.cbz"]) == [nil, nil])
        #expect(numbers(["Volume 1/ch 1.cbz", "Volume 2/ch 1.cbz"]) == [nil, nil])
        let named = LocalSource.chapters(["S/Volume 1/ch 1 - Dawn.cbz", "S/Bonus/Extra.cbz"], in: "S")
        #expect(named.map(\.title) == ["Bonus Extra", "Volume 1 ch 1 - Dawn"])
        let clear = LocalSource.chapters(["S/Volume 1/ch 1 - Dawn.cbz"], in: "S")[0]
        #expect(clear.title == "Dawn" && clear.number == 1 && clear.volume == "1")
    }

    @Test func addingFiles() async throws {
        let first = try zip("Story ch 1.cbz", ["1.jpg": picture()]), other = try zip("other/Story ch 1.cbz", ["1.jpg": picture(70)])
        let text = folder.appending(path: "words.zip")
        try FileManager.default.copyItem(at: zip("w.zip", ["a.txt": Data("x".utf8)]), to: text)
        let pages = folder.appending(path: "Folder Story")
        for name in ["1.jpg", "extra/1.jpg"] {
            try FileManager.default.createDirectory(at: pages.appending(path: name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try picture().write(to: pages.appending(path: name))
        }
        #expect(FileImport.suggestedName([first]) == "Story" && FileImport.folderName("../a/b:c") == "a b c" && FileImport.folderName(" . ") == "Untitled")
        let result = await FileImport.add([first, other, text], to: "Story", root: root)
        #expect(result.added == 2 && result.problems.count == 1)
        #expect(await FileImport.add([first], to: "Story", root: root).known == 1)
        #expect(LocalSource.books(in: "Story", root: root).count == 2)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(await FileImport.add([pages], to: "Folders", root: root).added == 2)
        #expect(LocalSource.books(in: "Folders", root: root) == ["Folders/extra", "Folders/Folder Story"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Folders/Folder Story").path) == ["1.jpg"])
    }

    @Test func pagesForOtherApps() throws {
        let image = picture(900, 9000), file = try PageExport.file(image, named: "A/B: Page 1")
        #expect(file.lastPathComponent == "A B  Page 1.jpg")
        #expect(try Data(contentsOf: file) == image)
        #expect(throws: (any Error).self) { try PageExport.file(Data("no".utf8), named: "x") }
        for y in [0, 0.5, 1] {
            let cover = try #require(UIImage(data: PageExport.cover(image, around: y))?.cgImage)
            #expect(cover.width == 900 && cover.height == 1350)
        }
        #expect(try UIImage(data: PageExport.preview(image))?.cgImage?.width == 420)
    }

    @MainActor @Test func libraryAndCovers() async throws {
        let app = AppModel(store: try .inMemory(), preferences: Preferences(), savesPreferences: false, filesFolder: root)
        let file = try zip("Tale ch 1.cbz", ["1.jpg": picture(), "2.jpg": picture()])
        #expect(try await app.addFiles([file], to: "Tale").added == 1)
        let manga = try #require(try await app.store.manga("files|Tale"))
        #expect(manga.inLibrary && manga.cover != nil)
        let cover = try #require(manga.cover)
        #expect(try await app.images.data(cover, from: app.source(.files)) == picture())
        try await app.setCover(picture(), around: 0.5, for: manga)
        let chosen = try #require(try await app.store.manga(manga.id)?.cover)
        #expect(chosen.url.scheme == Manga.customCoverScheme)
        #expect(try await !app.images.data(chosen, from: nil).isEmpty)
        #expect(try await app.store.read { try LibraryStore.customCovers($0) } == [chosen.url.lastPathComponent])
        try await app.deleteFiles(of: manga)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Tale").path) && FileManager.default.fileExists(atPath: file.path))
        #expect(try await app.store.manga(manga.id) == nil)
        await #expect(throws: (any Error).self) { try await app.addFiles([folder.appending(path: "gone.cbz")], to: "Gone") }
    }
}
