#if DEBUG
import Foundation
import LibraryKit
import SourceKit
import UIKit

/// Invented manga and drawn pages, for automated tests and screenshots. Not part of release builds.
enum DemoMode {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-demo") }

    @MainActor static func makeApp() -> AppModel {
        var preferences = Preferences()
        for theme in Theme.allCases where ProcessInfo.processInfo.arguments.contains("-theme-\(theme.rawValue)") { preferences.theme = theme }
        if ProcessInfo.processInfo.arguments.contains("-continue") { (preferences.showContinueButton, preferences.showCategoryCounts) = (true, true) }
        let images = ImagePipeline(folder: .temporaryDirectory.appending(path: "DemoImages-\(UUID().uuidString)"))
        let app = AppModel(store: try! .inMemory(), preferences: preferences, images: images, savesPreferences: false, extraSources: [DemoSource(), DemoSource(id: SourceID(rawValue: "demo2"), name: "Second Shelf")])
        if !ProcessInfo.processInfo.arguments.contains("-empty") { Task { await seed(app) } }
        return app
    }

    @MainActor private static func seed(_ app: AppModel) async {
        let source = DemoSource()
        for (index, summary) in DemoSource.all.prefix(9).enumerated() {
            guard let manga = try? await app.store.remember(summary, from: source.id) else { continue }
            try? await app.store.setInLibrary(true, manga: [manga.id])
            let chapters = (try? await source.chapters(mangaID: summary.id)) ?? []
            _ = try? await app.store.refresh(manga.id, details: source.details(mangaID: summary.id), chapters: Array(chapters.dropFirst(index % 3)),
                                             now: Date(timeIntervalSinceNow: -86400))
            _ = try? await app.store.refresh(manga.id, details: nil, chapters: chapters)
            guard index % 2 == 0, let saved = try? await app.store.read({ [id = manga.id] in try LibraryStore.chapters($0, of: id) }) else { continue }
            for (offset, item) in saved.suffix(index + 1).enumerated() {
                let date = Date(timeIntervalSinceNow: -Double(offset) * 80_000 - 600)
                try? await app.store.saveProgress(chapterID: item.id, page: offset == 0 ? 3 : 0, isFinished: offset != 0, pageCount: 8, needsSync: false, now: date)
                try? await app.store.addSession(mangaID: manga.id, chapterID: item.id, startedAt: date, seconds: 400 + Double(offset * 130), pages: 8)
            }
        }
        try? await app.store.saveCategories([LibraryCategory(name: "Favorites", position: 0), LibraryCategory(name: "Slow burns", position: 1)])
    }
}

struct DemoSource: MangaSource {
    var id = SourceID(rawValue: "demo")
    let kind = SourceKind.komga
    var name = "Demo Shelf"

    private static let titles = ["The Lighthouse Below", "Paper Foxes", "Cartographer's Daughter", "Seven Quiet Winters", "Moth and Lantern", "Kitchen at Orbit 9",
                                 "The Last Tram Home", "Glass Orchard", "A Bell for Yuzu", "Tidewater Station", "Cloud Tailor", "Night Market Saints"]
    static let all: [MangaSummary] = titles.enumerated().map { index, title in
        MangaSummary(id: "\(index)", title: title, cover: ImageRef(url: URL(string: "demo://cover/\(index)")!))
    }

    func browse(_ listing: Listing, page: Int) async throws -> MangaPage {
        MangaPage(items: page > 0 ? [] : listing == .latest ? Self.all.reversed() : Self.all, hasMore: false)
    }

    func search(_ query: String, filters: [SourceFilter], page: Int) async throws -> MangaPage {
        MangaPage(items: page > 0 ? [] : Self.all.filter { query.isEmpty || $0.title.localizedStandardContains(query) }, hasMore: false)
    }

    func filters() async throws -> [SourceFilter] {
        [.init(id: "sort", name: "Sort by", control: .sort(options: ["Title", "Rating"], index: 0, ascending: true)),
         .init(id: "genre", name: "Genres", control: .group([.init(id: "a", name: "Adventure", control: .triState(.ignore)),
                                                             .init(id: "b", name: "Drama", control: .triState(.ignore))]))]
    }

    func details(mangaID: String) async throws -> MangaDetails {
        guard let summary = Self.all.first(where: { $0.id == mangaID }) else { throw SourceError.notFound }
        return MangaDetails(
            summary: summary,
            synopsis: "When the tide pulls back further than anyone remembers, a lighthouse keeper's apprentice finds a staircase leading down instead of up. "
                + "Each floor holds a room from a year that hasn't happened yet, and someone has been keeping the lamps lit.",
            authors: ["Mio Tanabe"], artists: ["R. Okafor"], genres: ["Adventure", "Mystery", "Drama", "Supernatural"], status: .ongoing,
            suggestedDirection: mangaID == "1" ? .webtoon : .rightToLeft)
    }

    func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let titles = ["Low Water", "The Second Stair", "Salt", "Lamp Oil"]
        return (1...24).reversed().map { (number: Int) -> ChapterInfo in
            let age = TimeInterval((25 - number) * 6 * 86400)
            return ChapterInfo(id: "\(mangaID)-\(number)", mangaID: mangaID, title: titles[number % 4], number: Double(number),
                               group: number % 5 == 0 ? "Harbor Scans" : "Tidepool", date: Date(timeIntervalSinceNow: -age))
        }
    }

    func pages(chapterID: String) async throws -> [ImageRef] {
        let count = ProcessInfo.processInfo.arguments.contains("-long") ? 200 : 8
        return (0..<count).map { ImageRef(url: URL(string: "demo://page/\(chapterID)/\($0)")!, chapterID: chapterID, index: $0) }
    }

    func imageData(_ image: ImageRef) async throws -> Data {
        let parts = image.url.pathComponents.filter { $0 != "/" }
        if image.url.host() == "cover" { return Self.cover(Int(parts[0]) ?? 0) }
        return Self.page(chapter: parts[0], index: image.index ?? 0, isStrip: parts[0].hasPrefix("1-"))
    }

    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { body($0.cgContext) }
    }

    private static func cover(_ index: Int) -> Data {
        draw(CGSize(width: 600, height: 900)) { context in
            let hue = CGFloat(index * 5 % 12) / 12
            let colors = [UIColor(hue: hue, saturation: 0.75, brightness: 0.85, alpha: 1), UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.28, alpha: 1)]
            let gradient = CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 200, y: 900), options: [])
            UIColor(white: 1, alpha: 0.85).setFill()
            context.fillEllipse(in: CGRect(x: 130 + index * 37 % 200, y: 120 + index * 53 % 160, width: 230, height: 230))
            for ridge in 0..<4 {
                UIColor(hue: hue, saturation: 0.8, brightness: 0.36 - CGFloat(ridge) * 0.08, alpha: 1).setFill()
                context.move(to: CGPoint(x: 0, y: 900))
                for x in stride(from: 0, through: 600, by: 20) {
                    let phase = Double(x) / 90 + Double(ridge * 2 + index)
                    let y: Double = 520 + Double(ridge) * 95 + 48 * sin(phase)
                    context.addLine(to: CGPoint(x: Double(x), y: y))
                }
                context.addLine(to: CGPoint(x: 600, y: 900))
                context.fillPath()
            }
            (titles[index % titles.count].uppercased() as NSString).draw(in: CGRect(x: 40, y: 660, width: 520, height: 220), withAttributes: [
                .font: UIFont.systemFont(ofSize: 58, weight: .black), .foregroundColor: UIColor.white])
        }
    }

    private static func page(chapter: String, index: Int, isStrip: Bool) -> Data {
        let size = isStrip ? CGSize(width: 800, height: 1500) : index == 5 ? CGSize(width: 1800, height: 1280) : CGSize(width: 900, height: 1280)
        return draw(size) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let rows = 3
            for row in 0..<rows {
                let split: CGFloat = (row + index) % 2 == 0 ? 0.35 : 0.65
                let height: CGFloat = (size.height - 100) / CGFloat(rows)
                for column in 0..<2 {
                    let width = size.width - 80
                    let left: CGFloat = column == 0 ? 40 : 40 + width * split
                    let share: CGFloat = column == 0 ? split : 1 - split
                    let panel = CGRect(x: left, y: 50 + height * CGFloat(row), width: width * share - 12, height: height - 14)
                    let shade = CGFloat((row * 2 + column + index) % 5)
                    UIColor(white: 0.95 - 0.13 * shade, alpha: 1).setFill()
                    context.fill(panel)
                    context.saveGState()
                    context.clip(to: panel)
                    UIColor(white: 0.1, alpha: 0.55).setFill()
                    for x in stride(from: panel.minX, to: panel.maxX, by: 16) {
                        for y in stride(from: panel.midY, to: panel.maxY, by: 16) {
                            let radius = 7 * (y - panel.midY) / (panel.height / 2)
                            context.fillEllipse(in: CGRect(x: x, y: y, width: radius, height: radius))
                        }
                    }
                    context.restoreGState()
                    UIColor.black.setStroke()
                    context.stroke(panel, width: 5)
                }
            }
            ("\(index + 1)" as NSString).draw(at: CGPoint(x: size.width / 2 - 40, y: size.height / 2 - 70), withAttributes: [
                .font: UIFont.systemFont(ofSize: 130, weight: .black), .foregroundColor: UIColor.black, .backgroundColor: UIColor.white])
        }
    }
}
#endif
