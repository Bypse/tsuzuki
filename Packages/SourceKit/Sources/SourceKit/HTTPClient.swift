import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SourceError.badResponse }
        return (data, http)
    }
}

public struct HTTPClient: Sendable {
    public static let userAgent = "Tsuzuki/1.0 (iOS manga reader; +https://github.com/Bypse/tsuzuki)"

    let transport: any HTTPTransport
    let limiter: RateLimiter?
    let headers: [String: String]

    public init(transport: any HTTPTransport = URLSessionTransport(), limiter: RateLimiter? = nil,
                headers: [String: String] = [:]) {
        self.transport = transport
        self.limiter = limiter
        self.headers = headers
    }

    /// Sends a request and returns the body, turning error statuses into `SourceError`.
    public func data(_ url: URL, method: String = "GET", body: Data? = nil, contentType: String = "application/json",
                     headers extra: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (key, value) in headers.merging(extra, uniquingKeysWith: { $1 }) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // Only reads are repeated automatically: repeating a write could apply it twice.
        let attempts = method == "GET" ? 3 : 1
        for attempt in 1...attempts {
            try await limiter?.acquire()
            let (data, response) = try await transport.send(request)
            switch response.statusCode {
            case 200..<300:
                return data
            case 401: throw SourceError.notSignedIn
            case 403: throw SourceError.forbidden
            case 404:
                // Suwayomi answers a wrong basic login with 404, but still asks for one.
                throw response.value(forHTTPHeaderField: "WWW-Authenticate") == nil ? SourceError.notFound : .notSignedIn
            case 429:
                let wait = Self.retryDelay(response)
                await limiter?.pause(for: .seconds(wait ?? 5))
                if attempt == attempts || (wait ?? 5) > 20 { throw SourceError.rateLimited(retryAfter: wait) }
                if limiter == nil { try await Task.sleep(for: .seconds(wait ?? 5)) }
            case 500...:
                if attempt == attempts { throw SourceError.server(status: response.statusCode) }
                try await Task.sleep(for: .milliseconds(400 * attempt))
            default:
                throw SourceError.server(status: response.statusCode)
            }
        }
        throw SourceError.badResponse
    }

    public func json<T: Decodable>(_ type: T.Type, _ url: URL, method: String = "GET", body: Data? = nil,
                                   headers: [String: String] = [:]) async throws -> T {
        try Self.decode(type, from: await data(url, method: method, body: body, headers: headers))
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw SourceError.badResponse }
    }

    /// Seconds to wait. MangaDex sends a Unix time; the standard header is a number of seconds.
    static func retryDelay(_ response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        if let text = response.value(forHTTPHeaderField: "X-RateLimit-Retry-After"), let time = Double(text) {
            return max(1, time - now.timeIntervalSince1970)
        }
        if let text = response.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(text) { return max(1, seconds) }
        return nil
    }
}

extension URL {
    /// Adds a path and query to a base address, keeping any folder the base already has.
    func endpoint(_ path: String, _ query: [(String, String)] = []) -> URL {
        var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        let base = parts.percentEncodedPath.hasSuffix("/") ? String(parts.percentEncodedPath.dropLast()) : parts.percentEncodedPath
        parts.path = (base.removingPercentEncoding ?? base) + "/" + path
        if !query.isEmpty {
            parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            // "+" is legal in a query but many servers read it as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return parts.url!
    }

    /// True when both addresses point at the same server, so credentials may be sent.
    func sharesOrigin(with other: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return scheme?.lowercased() == other.scheme?.lowercased()
            && host()?.lowercased() == other.host()?.lowercased() && port(self) == port(other)
    }
}

enum Dates {
    static func parse(_ text: String?) -> Date? {
        guard var text, !text.isEmpty else { return nil }
        if text.count == 10 { text += "T00:00:00Z" }
        // Some servers omit the zone and send up to seven fractional digits.
        text = text.replacing(#/\.\d+/#, with: "")
        if text.firstMatch(of: #/(Z|[+-]\d\d:?\d\d)$/#) == nil { text += "Z" }
        guard let date = try? Date(text, strategy: .iso8601) else { return nil }
        return date.timeIntervalSince1970 < 0 ? nil : date
    }
}

/// Builds JSON bodies from plain values.
func jsonBody(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
}
