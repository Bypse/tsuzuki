import CoreGraphics
import Foundation
import SourceKit
import UIKit

/// The pages of one chapter on this device: a CBZ, ZIP or PDF file, or a folder of pictures.
enum ComicBook {
    case zip(ZipArchive, pages: [ZipArchive.Entry])
    case pdf(URL, count: Int)
    case folder([URL])

    static let imageTypes: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic", "heif", "bmp", "tif", "tiff", "jxl"]
    static let bookTypes: Set<String> = ["cbz", "zip", "pdf"]

    static func isImage(_ name: String) -> Bool {
        let file = name.split(separator: "/").last.map(String.init) ?? name
        return !file.hasPrefix(".") && !name.hasPrefix("__MACOSX/") && imageTypes.contains((file as NSString).pathExtension.lowercased())
    }

    /// Orders "page 2" before "page 10".
    static func inOrder(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    init(_ url: URL) throws {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            self = .folder(try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { Self.isImage($0.lastPathComponent) }.sorted { Self.inOrder($0.lastPathComponent, $1.lastPathComponent) })
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw SourceError.service("This file is no longer on your device.") }
        switch url.pathExtension.lowercased() {
        case "cbz", "zip":
            let archive = try ZipArchive(url: url)
            self = .zip(archive, pages: archive.entries.filter { Self.isImage($0.name) }.sorted { Self.inOrder($0.name, $1.name) })
        case "pdf":
            guard let document = CGPDFDocument(url as CFURL) else { throw SourceError.service("This PDF is damaged.") }
            guard document.isUnlocked else { throw SourceError.service("This PDF is protected with a password.") }
            self = .pdf(url, count: document.numberOfPages)
        case "cbr", "rar": throw SourceError.service("CBR and RAR files aren't supported. Convert them to CBZ first.")
        default: throw SourceError.service("Tsuzuki opens CBZ, ZIP and PDF files, and folders of pictures.")
        }
    }

    var count: Int {
        switch self {
        case .zip(_, let pages): pages.count
        case .pdf(_, let count): count
        case .folder(let files): files.count
        }
    }

    func page(_ index: Int) throws -> Data {
        guard (0..<count).contains(index) else { throw SourceError.notFound }
        switch self {
        case .zip(let archive, let pages): return try archive.contents(of: pages[index])
        case .pdf(let url, _): return try Self.draw(url, page: index + 1)
        case .folder(let files): return try Data(contentsOf: files[index])
        }
    }

    private static func draw(_ url: URL, page number: Int) throws -> Data {
        guard let page = CGPDFDocument(url as CFURL)?.page(at: number) else { throw SourceError.notFound }
        let box = page.getBoxRect(.cropBox)
        let isTurned = abs(page.rotationAngle) % 180 == 90
        let natural = isTurned ? CGSize(width: box.height, height: box.width) : box.size
        guard natural.width > 0, natural.height > 0 else { throw SourceError.badResponse }
        // Sharp enough to zoom in on, without running out of memory on very tall pages.
        let scale = min(2000 / natural.width, 9000 / natural.height)
        let size = CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.92) { renderer in
            let context = renderer.cgContext
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // PDF pages are measured from the bottom up.
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: scale, y: -scale)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: natural), rotate: 0, preserveAspectRatio: true))
            context.clip(to: box)
            context.drawPDFPage(page)
        }
    }

    // MARK: Details

    /// What many comic tools write beside the pages.
    struct Info { var writers: [String] = [], artists: [String] = [], genres: [String] = []; var summary = ""; var direction: ReadingDirection? }

    var info: Info {
        let data: Data? = switch self {
        case .zip(let archive, _): archive.entries.first { ($0.name as NSString).lastPathComponent.lowercased() == "comicinfo.xml" }.flatMap { try? archive.contents(of: $0) }
        case .pdf: nil
        case .folder(let files): files.first.flatMap { try? Data(contentsOf: $0.deletingLastPathComponent().appending(path: "ComicInfo.xml")) }
        }
        guard let data else { return Info() }
        let reader = InfoReader(), parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        func list(_ key: String) -> [String] {
            (reader.values[key] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let direction: ReadingDirection? = switch reader.values["Manga"] {
        case "YesAndRightToLeft": .rightToLeft
        case "No": .leftToRight
        default: nil
        }
        return Info(writers: list("Writer"), artists: list("Penciller"), genres: list("Genre"),
                    summary: (reader.values["Summary"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines), direction: direction)
    }

    private final class InfoReader: NSObject, XMLParserDelegate {
        var values: [String: String] = [:]
        private var current = ""
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) { current = name }
        func parser(_ parser: XMLParser, foundCharacters text: String) { values[current, default: ""] += text }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { current = "" }
    }
}
