import LibraryKit
import SourceKit
import SwiftUI

/// Installs and removes extensions on a Suwayomi server.
struct ExtensionsScreen: View {
    @Environment(AppModel.self) private var app
    let server: Server

    @State private var extensions: [SuwayomiExtension]?
    @State private var busy: Set<String> = []
    @State private var query = ""
    @State private var language = Locale.current.language.languageCode?.identifier ?? "en"
    @State private var showsAdult = false
    @State private var problem: (any Error)?
    @State private var showsRepositories = false

    private func matches(_ item: SuwayomiExtension) -> Bool {
        (query.isEmpty || item.name.localizedStandardContains(query)) && (showsAdult || item.isInstalled || !item.isAdult)
    }

    var body: some View {
        Group {
            if let extensions { list(extensions) } else if let problem { ProblemView(error: problem) { Task { await load() } } } else { ProgressView() }
        }
        .navigationTitle("Extensions").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search extensions")
        .toolbar {
            Menu("Options", systemImage: "ellipsis") {
                Button("Repositories", systemImage: "shippingbox") { showsRepositories = true }
                Picker("Language", selection: $language) {
                    Text("All languages").tag("")
                    ForEach(languages, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
                }
                .pickerStyle(.menu)
                Toggle("Show adult extensions", isOn: $showsAdult)
            }
        }
        .sheet(isPresented: $showsRepositories, onDismiss: { Task { await load() } }) {
            if let client = app.suwayomiServer(server) { RepositoriesSheet(client: client) }
        }
        .task { if extensions == nil { await load() } }
        .refreshable { await load() }
        .themedBackground()
    }

    private var languages: [String] { Set((extensions ?? []).map(\.lang)).union([language]).subtracting(["", "all"]).sorted() }

    @ViewBuilder
    private func list(_ extensions: [SuwayomiExtension]) -> some View {
        let shown = extensions.filter(matches)
        let installed = shown.filter(\.isInstalled)
        let available = shown.filter { !$0.isInstalled && (language.isEmpty || $0.lang == language || $0.lang == "all") }
        List {
            if !installed.isEmpty { Section("Installed") { ForEach(installed) { row($0) } } }
            if !available.isEmpty { Section("Available") { ForEach(available) { row($0) } } }
        }
        .overlay {
            if extensions.isEmpty {
                ContentUnavailableView {
                    Label("No extensions", systemImage: "puzzlepiece.extension")
                } description: { Text("Add an extension repository to see what it offers.") } actions: {
                    Button("Add a Repository") { showsRepositories = true }.buttonStyle(.glassProminent)
                }
            } else if installed.isEmpty, available.isEmpty {
                ContentUnavailableView("No matches", systemImage: "magnifyingglass", description: Text("Try another language or search."))
            }
        }
    }

    private func row(_ item: SuwayomiExtension) -> some View {
        let language: String = Locale.current.localizedString(forIdentifier: item.lang) ?? item.lang
        let facts: [String?] = [language, item.versionName, item.isObsolete ? "Obsolete" : nil, item.isAdult ? "18+" : nil]
        return HStack {
            VStack(alignment: .leading) {
                Text(item.name)
                Text(facts.compactMap(\.self).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if busy.contains(item.id) { ProgressView() } else if item.isInstalled {
                if item.hasUpdate { Button("Update") { perform(.update, on: item) } }
                Button("Remove", role: .destructive) { perform(.uninstall, on: item) }
            } else { Button("Install") { perform(.install, on: item) } }
        }
        .buttonStyle(.bordered).controlSize(.small)
    }

    private func load() async {
        guard let client = app.suwayomiServer(server) else { return }
        do {
            // Show what the server already knows while it refreshes its catalogue.
            if extensions == nil { extensions = try await client.extensions().nilIfEmpty }
            extensions = try await client.refreshExtensions()
            problem = nil
        } catch {
            if extensions == nil, !error.isCancellation { problem = error } else { app.show(error) }
        }
    }

    private func perform(_ action: SuwayomiServer.ExtensionAction, on item: SuwayomiExtension) {
        guard let client = app.suwayomiServer(server) else { return }
        busy.insert(item.id)
        Task {
            defer { busy.remove(item.id) }
            do {
                try await client.perform(action, on: item.id)
                extensions = try await client.extensions()
                try await app.reloadSources(of: app.servers.first { $0.id == server.id } ?? server)
            } catch { app.show(error) }
        }
    }
}

private struct RepositoriesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let client: SuwayomiServer
    @State private var stores: [SuwayomiStore]?
    @State private var address = ""
    @State private var isAdding = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/index.min.json", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button { add() } label: { if isAdding { ProgressView() } else { Text("Add Repository") } }.disabled(address.isEmpty || isAdding)
                } footer: {
                    Text(message ?? "Extensions run code on your server. Only add repositories you trust.")
                        .foregroundStyle(message == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
                if let stores, !stores.isEmpty {
                    Section("Added") {
                        ForEach(stores) { store in
                            VStack(alignment: .leading) {
                                Text(store.name)
                                Text(store.indexUrl).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .onDelete { offsets in
                            let removed = offsets.map { stores[$0].indexUrl }
                            Task { await change { for url in removed { try await client.removeStore(url) } } }
                        }
                    }
                }
            }
            .navigationTitle("Repositories").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .task { await change {} }
    }

    private func add() {
        let url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        isAdding = true
        Task {
            if await change({ try await client.addStore(url) }) { address = "" }
            isAdding = false
        }
    }

    @discardableResult
    private func change(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            stores = try await client.stores()
            message = nil
            return true
        } catch {
            if !error.isCancellation { message = error.explanation }
            return false
        }
    }
}

private extension Array { var nilIfEmpty: Self? { isEmpty ? nil : self } }
