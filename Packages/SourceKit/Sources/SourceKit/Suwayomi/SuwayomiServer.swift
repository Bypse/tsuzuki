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
    /// Missing from servers saved by version 1.0.
    public var isConfigurable: Bool?

    public init(id: String, name: String, displayName: String, lang: String, iconUrl: String, contentWarning: String, supportsLatest: Bool,
                isConfigurable: Bool? = nil) {
        (self.id, self.name, self.displayName, self.lang) = (id, name, displayName, lang)
        (self.iconUrl, self.contentWarning, self.supportsLatest, self.isConfigurable) = (iconUrl, contentWarning, supportsLatest, isConfigurable)
    }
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
    private var session: Session?
    private var signIn: Task<Session, any Error>?

    /// How the server remembers us, depending on its login mode.
    private enum Session: Sendable {
        case token(String)
        /// The cookie itself is kept by the transport.
        case cookie

        var headers: [String: String] {
            if case .token(let token) = self { ["Authorization": "Bearer \(token)"] } else { [:] }
        }
    }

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
        return try await run("{ sources { nodes { id name displayName lang iconUrl contentWarning supportsLatest isConfigurable } } }", as: Reply.self)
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
    private struct Envelope<T: Decodable>: Decodable { let data: T? }
    private struct Failure: Decodable {
        struct Problem: Decodable { let message: String }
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
            // Not signed in yet, or the session expired.
            let headers = try await freshSession().headers
            return try Self.unwrap(type, await http.data(url, method: "POST", body: body, headers: headers))
        }
    }

    private static func unwrap<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        // Errors come first: a failed request also has gaps in its data, which wouldn't decode.
        if let message = try HTTPClient.decode(Failure.self, from: data).errors?.first?.message {
            if message.localizedCaseInsensitiveContains("unauthorized") { throw SourceError.notSignedIn }
            // The server puts "Exception while fetching data (/path) : " in front of the useful part.
            // After it come details for programmers.
            let useful = message.replacing(#/^Exception while fetching data \([^)]*\) : /#, with: "")
                .split(whereSeparator: \.isNewline).first.map(String.init) ?? "null"
            throw SourceError.service(useful == "null" ? "The server ran into a problem with this request." : useful)
        }
        guard let value = try HTTPClient.decode(Envelope<T>.self, from: data).data else { throw SourceError.badResponse }
        return value
    }

    private var canSignIn: Bool { if case .password = login { true } else { false } }

    private func authorization() -> [String: String] {
        if let session { return session.headers }
        if let basic = login.basicHeader { return ["Authorization": basic] }
        return [:]
    }

    /// Signs in once, however many requests are waiting for it.
    private func freshSession() async throws -> Session {
        if let signIn { return try await signIn.value }
        guard case .password(let user, let password) = login else { throw SourceError.notSignedIn }
        let (http, base) = (http, base)
        let task = Task { () async throws -> Session in
            // The server doesn't say which login mode it uses, so try each and see which one it accepts.
            if let token = try await Self.token(user: user, password: password, base: base, http: http),
               try await Self.accepts(.token(token), base: base, http: http) { return .token(token) }
            try await Self.submitLoginForm(user: user, password: password, base: base, http: http)
            guard try await Self.accepts(.cookie, base: base, http: http) else { throw SourceError.notSignedIn }
            return .cookie
        }
        signIn = task
        defer { signIn = nil }
        let fresh = try await task.value
        session = fresh
        return fresh
    }

    private static func token(user: String, password: String, base: URL, http: HTTPClient) async throws -> String? {
        struct Reply: Decodable { struct Login: Decodable { let accessToken: String }; let login: Login }
        let body = try jsonBody([
            "query": "mutation($u: String!, $p: String!) { login(input: {username: $u, password: $p}) { accessToken } }",
            "variables": ["u": user, "p": password],
        ] as [String: Any])
        do {
            return try unwrap(Reply.self, await http.data(base.endpoint("api/graphql"), method: "POST", body: body)).login.accessToken
        } catch SourceError.service { return nil } catch SourceError.notSignedIn { return nil }
    }

    private static func accepts(_ session: Session, base: URL, http: HTTPClient) async throws -> Bool {
        let body = try jsonBody(["query": "{ sources { nodes { id } } }"])
        do {
            _ = try unwrap(Anything.self, await http.data(base.endpoint("api/graphql"), method: "POST", body: body, headers: session.headers))
            return true
        } catch SourceError.notSignedIn { return false }
    }

    /// Fills in the web page used by the "simple login" mode. The transport keeps the cookie it sets.
    private static func submitLoginForm(user: String, password: String, base: URL, http: HTTPClient) async throws {
        do {
            let page = String(decoding: try await http.data(base.endpoint("login.html")), as: UTF8.self)
            guard let match = page.firstMatch(of: #/name="csrf-token" value="([^"]+)"/#) else { throw SourceError.notSignedIn }
            let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let form = [("user", user), ("pass", password), ("csrf-token", String(match.1))]
                .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&")
            // Ask to be sent back to this small page rather than the whole web interface.
            let url = base.endpoint("login.html", [("redirect", base.endpoint("login.html").path())])
            _ = try await http.data(url, method: "POST", body: Data(form.utf8), contentType: "application/x-www-form-urlencoded")
        } catch SourceError.notFound { throw SourceError.notSignedIn }
    }

    func image(_ url: URL) async throws -> Data {
        guard url.sharesOrigin(with: base) else { throw SourceError.forbidden }
        do {
            return try await http.data(url, headers: authorization())
        } catch SourceError.notSignedIn where canSignIn {
            return try await http.data(url, headers: freshSession().headers)
        }
    }

    /// Loads the server's icons, which don't belong to one source.
    public nonisolated var icons: SuwayomiSource {
        SuwayomiSource(id: SourceID(rawValue: "suwayomi-icons"), info: .init(id: "", name: "", displayName: "", lang: "", iconUrl: "", contentWarning: "",
                                                                             supportsLatest: false), server: self)
    }

    public nonisolated func icon(_ path: String) -> ImageRef? { path.isEmpty ? nil : resolve(path).map { ImageRef(url: $0) } }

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
