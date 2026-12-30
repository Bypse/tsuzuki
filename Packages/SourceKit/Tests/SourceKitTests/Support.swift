import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SourceKit

/// Answers requests from a closure and records them.
actor FakeTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest, Int) -> (Int, [String: String], String)
    private let handler: Handler
    private(set) var requests: [URLRequest] = []

    init(_ handler: @escaping Handler) { self.handler = handler }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (status, headers, body) = handler(request, requests.count)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    }
}

func object(_ data: Data?) -> [String: Any] {
    (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
}
