import LibraryKit
import Observation
import SourceKit

/// Extensions on every connected Suwayomi server.
@MainActor @Observable
final class ExtensionManager {
    /// Kept on purpose: there is one of each for as long as the app runs.
    private let app: AppModel
    private(set) var lists: [String: [SuwayomiExtension]] = [:]
    private(set) var problems: [String: any Error] = [:]
    /// Extensions being changed, as "server|package".
    private(set) var busy: Set<String> = []

    init(app: AppModel) { self.app = app }

    var servers: [Server] { app.servers.filter { $0.kind == .suwayomi } }
    var updateCount: Int { servers.reduce(0) { $0 + (lists[$1.id] ?? []).count { $0.isInstalled && $0.hasUpdate } } }

    func isBusy(_ item: SuwayomiExtension, on server: Server) -> Bool { busy.contains("\(server.id)|\(item.id)") }

    /// Asks each server what it already knows, which is quick and needs no internet access on its side.
    func loadAll() async { for server in servers { await load(server, refreshing: false) } }

    func load(_ server: Server, refreshing: Bool) async {
        guard let client = app.suwayomiServer(server) else { return }
        do {
            if !refreshing || lists[server.id] == nil { lists[server.id] = try await client.extensions() }
            if refreshing { lists[server.id] = try await client.refreshExtensions() }
            problems[server.id] = nil
            // Extensions may have changed elsewhere, and version 1.0 saved less about each source.
            try await app.reloadSources(of: app.servers.first { $0.id == server.id } ?? server)
        } catch { if !error.isCancellation { problems[server.id] = error } }
    }

    func perform(_ action: SuwayomiServer.ExtensionAction, on items: [SuwayomiExtension], server: Server) async {
        guard let client = app.suwayomiServer(server) else { return }
        for item in items {
            let key = "\(server.id)|\(item.id)"
            guard busy.insert(key).inserted else { continue }
            do { try await client.perform(action, on: item.id) } catch { app.show(error) }
            busy.remove(key)
        }
        do {
            lists[server.id] = try await client.extensions()
            try await app.reloadSources(of: app.servers.first { $0.id == server.id } ?? server)
        } catch { app.show(error) }
    }

    func updateAll() async {
        for server in servers {
            let waiting = (lists[server.id] ?? []).filter { $0.isInstalled && $0.hasUpdate }
            if !waiting.isEmpty { await perform(.update, on: waiting, server: server) }
        }
    }
}
