import Foundation
import LibraryKit
import Observation
import SourceKit

private struct AniListReply<T: Decodable>: Decodable { let data: T }

/// Optional progress tracking with an AniList account.
@MainActor @Observable
final class AniList {
    struct Media: Identifiable, Hashable, Sendable {
        let id: Int
        let title: String
        let cover: URL?
        let year: Int?
        let chapters: Int?
    }

    private struct Account: Codable { let token: String; let name: String }

    /// Kept on purpose: there is one of each for as long as the app runs.
    private let app: AppModel
    private var account: Account?
    var userName: String? { account?.name }
    var isSignedIn: Bool { account != nil }

    init(app: AppModel) {
        self.app = app
        account = Keychain.get(Account.self, for: "anilist")
    }

    static func signInPage(clientID: String) -> URL? {
        guard !clientID.isEmpty, clientID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://anilist.co/api/v2/oauth/authorize?client_id=\(clientID)&response_type=token")
    }

    func signIn(token: String) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        struct Reply: Decodable { struct Viewer: Decodable { let name: String }; let Viewer: Viewer }
        let name = try await Self.run("{ Viewer { name } }", [:], token: token, as: Reply.self).Viewer.name
        let account = Account(token: token, name: name)
        Keychain.set(account, for: "anilist")
        self.account = account
    }

    func signOut() {
        Keychain.remove("anilist")
        account = nil
    }

    func search(_ title: String) async throws -> [Media] {
        struct Reply: Decodable {
            struct Page: Decodable { let media: [Item] }
            struct Item: Decodable {
                struct Title: Decodable { let userPreferred: String }
                struct Cover: Decodable { let large: URL? }
                struct Start: Decodable { let year: Int? }
                let id: Int
                let title: Title
                let coverImage: Cover?
                let startDate: Start?
                let chapters: Int?
            }
            let Page: Page
        }
        let query = """
            query($q: String) { Page(perPage: 12) { media(search: $q, type: MANGA) {
              id title { userPreferred } coverImage { large } startDate { year } chapters
            } } }
            """
        return try await Self.run(query, ["q": title], token: account?.token, as: Reply.self).Page.media.map {
            Media(id: $0.id, title: $0.title.userPreferred, cover: $0.coverImage?.large, year: $0.startDate?.year, chapters: $0.chapters)
        }
    }

    /// Moves the list entry forward. Never lowers what's already recorded.
    func report(_ manga: Manga, chapter: Double) async {
        guard let account, let id = (try? await app.store.manga(manga.id))?.trackerID, chapter >= 1 else { return }
        struct Current: Decodable {
            struct Media: Decodable { struct Entry: Decodable { let progress: Int?; let status: String? }; let mediaListEntry: Entry?; let chapters: Int? }
            let Media: Media
        }
        struct Saved: Decodable { struct Entry: Decodable { let id: Int }; let SaveMediaListEntry: Entry }
        do {
            let media = try await Self.run("query($id: Int) { Media(id: $id) { chapters mediaListEntry { progress status } } }",
                                           ["id": id], token: account.token, as: Current.self).Media
            let progress = Int(chapter)
            guard progress > media.mediaListEntry?.progress ?? 0 else { return }
            let status = media.chapters.map { progress >= $0 } == true ? "COMPLETED"
                : media.mediaListEntry?.status == "REPEATING" ? "REPEATING" : "CURRENT"
            _ = try await Self.run(
                "mutation($id: Int, $p: Int, $s: MediaListStatus) { SaveMediaListEntry(mediaId: $id, progress: $p, status: $s) { id } }",
                ["id": id, "p": progress, "s": status], token: account.token, as: Saved.self)
        } catch SourceError.notSignedIn {
            signOut()
            app.show("AniList signed you out. Sign in again in Settings.", symbol: "person.crop.circle.badge.exclamationmark")
        } catch { app.show(error) }
    }

    private static func run<T: Decodable & Sendable>(_ query: String, _ variables: [String: any Sendable], token: String?, as type: T.Type) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables] as [String: Any])
        var headers = ["Accept": "application/json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        do {
            let data = try await HTTPClient().data(URL(string: "https://graphql.anilist.co")!, method: "POST", body: body, headers: headers)
            return try JSONDecoder().decode(AniListReply<T>.self, from: data).data
        } catch SourceError.server(status: 400) where token != nil {
            throw SourceError.notSignedIn // AniList answers 400 to a bad token.
        }
    }
}
