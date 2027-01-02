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
        let app = AppModel(store: try! .inMemory(), preferences: preferences, images: images, savesPreferences: false, 
                           extraSources: [DemoSource(), DemoSource(id: SourceID(rawValue: "demo2"), name: "Second Shelf")], transport: DemoServer(),
                           filesFolder: .temporaryDirectory.appending(path: "DemoManga-\(UUID().uuidString)"))
        if !ProcessInfo.processInfo.arguments.contains("-empty") {
            Task {
                await seed(app)
                if ProcessInfo.processInfo.arguments.contains("-files") { app.offerImport((try? await files()) ?? []) }
            }
        }
        return app
    }

    /// Real comics: two zipped by the system and one PDF, like someone would pick in the Files app.
    private static func files() async throws -> [URL] {
        let folder = URL.temporaryDirectory.appending(path: "DemoFiles-\(UUID().uuidString)")
        var result: [URL] = []
        for chapter in 1...2 {
            let pages = folder.appending(path: "pages \(chapter)"), target = folder.appending(path: "River Lanterns ch \(chapter).cbz")
            try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
            for page in 0..<(chapter == 1 ? 12 : 3) { try DemoSource.page(chapter: "x", index: page, isStrip: false).write(to: pages.appending(path: "\(page + 1).jpg")) }
            try Data("<ComicInfo><Writer>Ines Vale</Writer><Genre>Fantasy, Drama</Genre><Summary>Lanterns drift upstream.</Summary><Manga>No</Manga></ComicInfo>".utf8)
                .write(to: pages.appending(path: "ComicInfo.xml"))
            var failure: NSError?
            NSFileCoordinator().coordinate(readingItemAt: pages, options: .forUploading, error: &failure) { try? FileManager.default.copyItem(at: $0, to: target) }
            if let failure { throw failure }
            result.append(target)
        }
        let pdf = folder.appending(path: "River Lanterns ch 3.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 450, height: 640)).pdfData { context in
            for page in 0..<4 {
                context.beginPage()
                UIImage(data: DemoSource.page(chapter: "x", index: page, isStrip: false))?.draw(in: context.pdfContextBounds)
            }
        }.write(to: pdf)
        return result + [pdf]
    }

    @MainActor private static func seed(_ app: AppModel) async {
        if ProcessInfo.processInfo.arguments.contains("-server") {
            let info = SuwayomiSourceInfo(id: "7", name: "Night Reader", displayName: "Night Reader (EN)", lang: "en", iconUrl: "/icon/3", contentWarning: "SAFE",
                                          supportsLatest: true, isConfigurable: true)
            try? await app.store.save(Server(id: "demo", kind: .suwayomi, name: "Home Server", url: URL(string: "http://demo.test")!, sources: [info]))
        }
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
            // Each series has its own pace, so the calendar has something on several days.
            let index = Int(mangaID) ?? 0, pace = 3 + index % 5
            let age = TimeInterval(((24 - number) * pace + index % 3) * 86400 + 3600)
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

    fileprivate static func cover(_ index: Int) -> Data {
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

    fileprivate static func page(chapter: String, index: Int, isStrip: Bool) -> Data {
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
/// Pretends to be a Suwayomi server with a few extensions.
private actor DemoServer: HTTPTransport {
    private var isInstalled = [true, true, false, false], hasUpdate = [true, false, false, false], savesData = true, quality = "2"

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { throw URLError(.badURL) }
        if url.pathComponents.contains("icon") { return (DemoSource.cover(Int(url.lastPathComponent) ?? 0), reply) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let query = body?["query"] as? String ?? "", variables = body?["variables"] as? [String: Any] ?? [:]
        return (try JSONSerialization.data(withJSONObject: ["data": answer(query, variables)]), reply)
    }

    private func answer(_ query: String, _ variables: [String: Any]) -> [String: Any] {
        if query.contains("updateExtension") {
            let index = Int((variables["id"] as? String ?? "").suffix(1)) ?? 0
            isInstalled[index] = !query.contains("uninstall")
            hasUpdate[index] = false
            return ["updateExtension": [:] as [String: Any]]
        }
        if query.contains("fetchExtensions") { return ["fetchExtensions": ["extensions": extensions]] }
        if query.contains("{ extensions ") { return ["extensions": ["nodes": extensions]] }
        if query.contains("extensionStores") { return ["extensionStores": ["nodes": [] as [Any]]] }
        if query.contains("updateSourcePreference") {
            let change = (variables["input"] as? [String: Any])?["change"] as? [String: Any]
            if let on = change?["switchState"] as? Bool { savesData = on }
            if let choice = change?["listState"] as? String { quality = choice }
            return ["updateSourcePreference": ["preferences": options]]
        }
        if query.contains("preferences") { return ["source": ["preferences": options]] }
        if query.contains("{ sources ") {
            return ["sources": ["nodes": [["id": "7", "name": "Night Reader", "displayName": "Night Reader (EN)", "lang": "en", "iconUrl": "/icon/3",
                                           "contentWarning": "SAFE", "supportsLatest": true, "isConfigurable": true] as [String: Any]]]]
        }
        return [:]
    }

    private var extensions: [[String: Any]] {
        [("Night Reader", "en"), ("Harbor Comics", "all"), ("Papel y Tinta", "es"), ("Lantern Scans", "en")].enumerated().map { index, item in
            ["pkgName": "demo.\(index)", "name": item.0, "lang": item.1, "versionName": "1.4.\(index)", "iconUrl": "/icon/\(index + 3)", "isInstalled": isInstalled[index],
             "isObsolete": false, "hasUpdate": hasUpdate[index], "contentWarning": "SAFE"]
        }
    }

    private var options: [[String: Any]] {
        [["type": "SwitchPreference", "title": "Data saver", "summary": "Loads smaller pages", "visible": true, "enabled": true, "on": savesData, "onDefault": true],
         ["type": "ListPreference", "title": "Cover quality", "summary": "Now: %s", "visible": true, "enabled": true, "text": quality, "textDefault": "1",
          "entries": ["Low", "High"], "entryValues": ["1", "2"]],
         ["type": "EditTextPreference", "title": "Blocked groups", "summary": "Separate names with commas", "visible": true, "enabled": true, "text": "", "textDefault": ""],
         ["type": "MultiSelectListPreference", "title": "Formats", "summary": "", "visible": true, "enabled": true, "chosen": ["a"], "chosenDefault": ["a"],
          "entries": ["Manga", "Webtoons"], "entryValues": ["a", "b"]]]
    }
}
#endif
