import Foundation

public struct SuwayomiExtension: Identifiable, Hashable, Decodable, Sendable {
    public var id: String { pkgName }
    public let pkgName, name, lang, versionName, iconUrl: String
    public let isInstalled, isObsolete, hasUpdate: Bool
    public let contentWarning: String

    public var isAdult: Bool { contentWarning == "NSFW" }
}

public struct SuwayomiSourceInfo: Identifiable, Hashable, Codable, Sendable {
    public let id, name, displayName, lang, iconUrl, contentWarning: String
    public let supportsLatest: Bool
}

public struct SuwayomiStore: Identifiable, Hashable, Decodable, Sendable {
    public var id: String { indexUrl }
    public let name, indexUrl: String
}

/// A Suwayomi server: sign-in, extension management, and the GraphQL calls its sources use.
public actor SuwayomiServer {
    public nonisolated let base: URL
    private let login: ServerLogin
    private let http: HTTPClient
    private var accessToken: String?
    private var signIn: Task<String, any Error>?

    public init(base: URL, login: ServerLogin, transport: any HTTPTransport = URLSessionTransport()) {
        self.base = base
        self.login = login
        http = HTTPClient(transport: transport)
    }

    // MARK: Extensions

    /// Confirms the address and sign-in work.
    public func check() async throws { _ = try await sources() }

    public func sources() async throws -> [SuwayomiSourceInfo] {
        struct Reply: Decodable { let sources: Nodes<SuwayomiSourceInfo> }
        return try await run("{ sources { nodes { id name displayName lang iconUrl contentWarning supportsLatest } } }", as: Reply.self)
            .sources.nodes
    }

    private static let extensionFields = "pkgName name lang versionName iconUrl isInstalled isObsolete hasUpdate contentWarning"

    /// Asks the server to refresh its catalogue, then returns it.
    public func refreshExtensions() async throws -> [SuwayomiExtension] {
        struct Reply: Decodable { struct Box: Decodable { let extensions: [SuwayomiExtension] }; let fetchExtensions: Box }
        return try await run("mutation { fetchExtensions(input: {}) { extensions { \(Self.extensionFields) } } }", as: Reply.self)
            .fetchExtensions.extensions
    }

    public func extensions() async throws -> [SuwayomiExtension] {
        struct Reply: Decodable { let extensions: Nodes<SuwayomiExtension> }
        return try await run("{ extensions { nodes { \(Self.extensionFields) } } }", as: Reply.self).extensions.nodes
    }

    public enum ExtensionAction: String, Sendable { case install, update, uninstall }

    public func perform(_ action: ExtensionAction, on package: String) async throws {
        try await runIgnoringResult(
            "mutation($id: String!) { updateExtension(input: {id: $id, patch: {\(action.rawValue): true}}) { extension { pkgName } } }",
            ["id": package])
    }

    public func stores() async throws -> [SuwayomiStore] {
        struct Reply: Decodable { let extensionStores: Nodes<SuwayomiStore> }
        return try await run("{ extensionStores { nodes { name indexUrl } } }", as: Reply.self).extensionStores.nodes
    }

    public func addStore(_ url: String) async throws {
        try await runIgnoringResult(
            "mutation($url: String!) { addExtensionStore(input: {indexUrl: $url}) { extensionStore { indexUrl } } }", ["url": url])
    }

    public func removeStore(_ url: String) async throws {
        try await runIgnoringResult(
            "mutation($url: String!) { removeExtensionStore(input: {indexUrl: $url}) { extensionStore { indexUrl } } }", ["url": url])
    }

    // MARK: Requests

    struct Nodes<T: Decodable & Sendable>: Decodable, Sendable { let nodes: [T] }
    private struct Envelope<T: Decodable>: Decodable {
        struct Problem: Decodable { let message: String }
        let data: T?
        let errors: [Problem]?
    }
    private struct Anything: Decodable { init(from decoder: any Decoder) throws {} }

    nonisolated func runIgnoringResult(_ query: String, _ variables: [String: Any] = [:]) async throws {
        _ = try await send(body: jsonBody(["query": query, "variables": variables]), as: Anything.self)
    }

    nonisolated func run<T: Decodable & Sendable>(_ query: String, _ variables: [String: Any] = [:], as type: T.Type) async throws -> T {
        try await send(body: jsonBody(["query": query, "variables": variables]), as: type)
    }

    private func send<T: Decodable & Sendable>(body: Data, as type: T.Type) async throws -> T {
        let url = base.endpoint("api/graphql")
        do {
            return try Self.unwrap(type, await http.data(url, method: "POST", body: body, headers: authorization()))
        } catch SourceError.notSignedIn where canSignIn {
            // No token yet, or it expired.
            let token = try await freshToken()
            return try Self.unwrap(type, await http.data(url, method: "POST", body: body, headers: ["Authorization": "Bearer \(token)"]))
        }
    }

    private static func unwrap<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let reply = try HTTPClient.decode(Envelope<T>.self, from: data)
        if let message = reply.errors?.first?.message {
            if message.localizedCaseInsensitiveContains("unauthorized") { throw SourceError.notSignedIn }
            // The server puts "Exception while fetching data (/path) : " in front of the useful part.
            throw SourceError.service(message.replacing(#/^Exception while fetching data \([^)]*\) : /#, with: ""))
        }
        guard let value = reply.data else { throw SourceError.badResponse }
        return value
    }

    private var canSignIn: Bool { if case .password = login { true } else { false } }

    private func authorization() -> [String: String] {
        if let accessToken { return ["Authorization": "Bearer \(accessToken)"] }
        if let basic = login.basicHeader { return ["Authorization": basic] }
        return [:]
    }

    /// Signs in once, however many requests are waiting for it.
    private func freshToken() async throws -> String {
        if let signIn { return try await signIn.value }
        guard case .password(let user, let password) = login else { throw SourceError.notSignedIn }
        let (http, url) = (http, base.endpoint("api/graphql"))
        let body = try jsonBody([
            "query": "mutation($u: String!, $p: String!) { login(input: {username: $u, password: $p}) { accessToken } }",
            "variables": ["u": user, "p": password],
        ] as [String: Any])
        let task = Task {
            struct Reply: Decodable { struct Login: Decodable { let accessToken: String }; let login: Login }
            do {
                return try Self.unwrap(Reply.self, await http.data(url, method: "POST", body: body)).login.accessToken
            } catch SourceError.service { throw SourceError.notSignedIn }
        }
        signIn = task
        defer { signIn = nil }
        let token = try await task.value
        accessToken = token
        return token
    }

    func image(_ url: URL) async throws -> Data {
        guard url.sharesOrigin(with: base) else { throw SourceError.forbidden }
        do {
            return try await http.data(url, headers: authorization())
        } catch SourceError.notSignedIn where canSignIn {
            return try await http.data(url, headers: ["Authorization": "Bearer \(freshToken())"])
        }
    }

    /// Resolves an image path from the server. Servers in a subfolder may or may not include it in the path.
    nonisolated func resolve(_ path: String) -> URL? {
        if path.contains("://") { return URL(string: path) }
        var prefix = base.absoluteString
        while prefix.hasSuffix("/") { prefix.removeLast() }
        let folder = base.path()
        if folder.count > 1, path.hasPrefix(folder + "/") { prefix.removeLast(folder.count) }
        return URL(string: prefix + (path.hasPrefix("/") ? path : "/" + path))
    }
}
