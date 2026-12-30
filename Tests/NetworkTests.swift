import Foundation
import Network
import SourceKit
import Testing

/// Checks how Apple's networking handles a reply that asks for a login, which Komga and Suwayomi both send.
@Suite struct NetworkTests {
    @Test(.timeLimit(.minutes(1))) func wrongLoginIsReportedRatherThanHanging() async throws {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let reply = "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Realm\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                if case .ready = state { continuation.resume(returning: listener?.port?.rawValue ?? 0) }
            }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        for login in [ServerLogin.apiKey("wrong"), .password(user: "u", password: "wrong")] {
            let source = KomgaSource(id: .init(rawValue: "k"), name: "Komga", base: base, login: login)
            await #expect(throws: SourceError.notSignedIn) { try await source.check() }
        }
    }
}
