import LibraryKit
import SourceKit
import SwiftUI

/// Extensions on every connected Suwayomi server.
struct ExtensionList: View {
    @Environment(AppModel.self) private var app
    let query: String
    @State private var refreshed = false

    private var manager: ExtensionManager { app.extensions }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            if manager.servers.isEmpty {
                ContentUnavailableView {
                    Label("Connect Suwayomi first", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Tachiyomi extensions run on a Suwayomi server, such as your computer. Tsuzuki manages them from here.")
                } actions: { NavigationLink("Add a Server", value: Page.servers).buttonStyle(.glassProminent) }
            }
            ForEach(manager.servers) { server in
                if manager.servers.count > 1 { Text(server.name).font(.title3.weight(.semibold)).padding(.top, 14) }
                if let list = manager.lists[server.id] { sections(list, server) } else if let problem = manager.problems[server.id] {
                    ProblemView(error: problem) { Task { await manager.load(server, refreshing: true) } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(30) }
            }
        }
        .task {
            // The server only looks for new versions when asked to.
            guard !refreshed else { return }
            refreshed = true
            for server in manager.servers { await manager.load(server, refreshing: true) }
        }
    }

    @ViewBuilder
    private func sections(_ list: [SuwayomiExtension], _ server: Server) -> some View {
        let shown = list.filter { item in
            (query.isEmpty || item.name.localizedStandardContains(query))
                && (item.isInstalled || (app.preferences.showsAdultExtensions || !item.isAdult) && !app.preferences.hiddenLanguages.contains(item.lang))
        }
        let updates = shown.filter { $0.isInstalled && $0.hasUpdate }
        let installed = shown.filter { $0.isInstalled && !$0.hasUpdate }
        let available = Dictionary(grouping: shown.filter { !$0.isInstalled }) { languageName($0.lang) }
        if !updates.isEmpty {
            HStack {
                RowHeading("Updates")
                Button("Update All") { Task { await manager.perform(.update, on: updates, server: server) } }.font(.subheadline.weight(.semibold))
            }
            .padding(.top, 12)
            ForEach(updates) { row($0, server) }
        }
        if !installed.isEmpty {
            RowHeading("Installed").padding(.top, 12)
            ForEach(installed) { row($0, server) }
        }
        ForEach(available.keys.sorted { ($0 == "Multi" ? 0 : 1, $0) < ($1 == "Multi" ? 0 : 1, $1) }, id: \.self) { language in
            RowHeading(language).padding(.top, 12)
            ForEach(available[language] ?? []) { row($0, server) }
        }
        if list.isEmpty {
            ContentUnavailableView {
                Label("No extensions", systemImage: "puzzlepiece.extension")
            } description: { Text("Add an extension repository to see what it offers.") } actions: { RepositoriesButton(server: server, others: [], isProminent: true) }
        } else if shown.isEmpty {
            ContentUnavailableView("No matches", systemImage: "magnifyingglass", description: Text("Try another search, or show more languages."))
        }
    }

    private func row(_ item: SuwayomiExtension, _ server: Server) -> some View {
        let facts: [String?] = [item.versionName, item.isObsolete ? "Obsolete" : nil, item.isAdult ? "18+" : nil]
        let client = app.suwayomiServer(server)
        return HStack(spacing: 14) {
            RemoteIcon(icon: client?.icon(item.iconUrl), source: client?.icons, symbol: "puzzlepiece.extension.fill", color: SourceKind.suwayomi.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                Text(facts.compactMap(\.self).joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if manager.isBusy(item, on: server) { ProgressView().frame(width: 44, height: 44) } else if item.isInstalled {
                if item.hasUpdate { action("Update", .update, item, server) }
                RowButton(title: "Remove \(item.name)", symbol: "trash") { Task { await manager.perform(.uninstall, on: [item], server: server) } }
            } else { action("Install", .install, item, server) }
        }
        .frame(minHeight: 58)
        // A new identity when it changes, or a row that moves to another group can keep its old buttons.
        .id("\(server.id)|\(item.id)|\(item.isInstalled)|\(item.hasUpdate)|\(item.versionName)")
    }

    private func action(_ title: String, _ action: SuwayomiServer.ExtensionAction, _ item: SuwayomiExtension, _ server: Server) -> some View {
        Button(title) { Task { await manager.perform(action, on: [item], server: server) } }
            .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityLabel("\(title) \(item.name)")
    }
}

/// Opens the repositories of a server, asking which one if there are several.
struct RepositoriesButton: View {
    @Environment(AppModel.self) private var app
    let server: Server
    let others: [Server]
    var isProminent = false
    @State private var chosen: Server?

    var body: some View {
        @Bindable var app = app
        Group {
            if isProminent { Button("Add a Repository") { chosen = server }.buttonStyle(.glassProminent) } else {
                Menu("Extension Options", systemImage: "shippingbox") {
                    ForEach([server] + others) { item in
                        Button(others.isEmpty ? "Repositories" : "Repositories on \(item.name)", systemImage: "shippingbox") { chosen = item }
                    }
                    Toggle("Show adult extensions", isOn: $app.preferences.showsAdultExtensions)
                }
            }
        }
        .sheet(item: $chosen, onDismiss: { Task { for server in [server] + others { await app.extensions.load(server, refreshing: true) } } }) {
            if let client = app.suwayomiServer($0) { RepositoriesSheet(client: client) }
        }
    }
}

// MARK: - Options

struct OptionsRoute: Hashable { let source: SourceID }

/// The settings an extension offers, stored on its server.
struct SourceOptionsScreen: View {
    @Environment(AppModel.self) private var app
    let sourceID: SourceID
    @State private var options: [SourceOption]?
    @State private var problem: (any Error)?
    @State private var isSaving = false

    private var source: SuwayomiSource? { app.source(sourceID) as? SuwayomiSource }

    var body: some View {
        Group {
            if let options {
                if options.isEmpty { ContentUnavailableView("No settings", systemImage: "gearshape", description: Text("This source has nothing to change.")) } else {
                    ThemedForm {
                        ForEach(options) { option in
                            Section { OptionField(option: option, save: save).disabled(!option.isEnabled || isSaving) } footer: {
                                if !option.summary.isEmpty { Text(option.summary) }
                            }
                        }
                    }
                }
            } else if let problem { ProblemView(error: problem) { Task { await load() } } } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .navigationTitle(app.sourceName(sourceID)).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .themedBackground()
    }

    private func load() async {
        problem = nil
        do {
            guard let source else { throw SourceError.service("The server for this source is no longer set up.") }
            options = try await source.options()
        } catch { if !error.isCancellation { problem = error } }
    }

    private func save(_ option: SourceOption) {
        guard let source else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do { options = try await source.save(option) } catch {
                app.show(error)
                await load()
            }
        }
    }
}

private struct OptionField: View {
    let option: SourceOption
    let save: (SourceOption) -> Void
    @State private var text = ""

    private func set(_ value: SourceOption.Value) {
        var changed = option
        changed.value = value
        save(changed)
    }

    var body: some View {
        switch option.value {
        case .toggle(let on): Toggle(option.title, isOn: Binding(get: { on }, set: { set(.toggle($0)) }))
        case .checkBox(let on): Toggle(option.title, isOn: Binding(get: { on }, set: { set(.checkBox($0)) }))
        case .text(let current):
            VStack(alignment: .leading, spacing: 8) {
                Text(option.title)
                HStack {
                    TextField(option.title, text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.secondary)
                        .onSubmit { if text != current { set(.text(text)) } }
                    if text != current { Button("Save") { set(.text(text)) } }
                }
            }
            .onChange(of: current, initial: true) { text = current }
        case .choice(let current, let choices):
            Picker(option.title, selection: Binding(get: { current }, set: { set(.choice($0, from: choices)) })) {
                if !choices.contains(where: { $0.value == current }) { Text("Not set").tag(current) }
                ForEach(choices, id: \.value) { Text($0.name).tag($0.value) }
            }
        case .choices(let current, let choices):
            DisclosureGroup {
                ForEach(choices, id: \.value) { choice in
                    Toggle(choice.name, isOn: Binding(get: { current.contains(choice.value) }, set: { on in
                        set(.choices(on ? current.union([choice.value]) : current.subtracting([choice.value]), from: choices))
                    }))
                }
            } label: { LabeledContent(option.title, value: "\(current.count) of \(choices.count)") }
        }
    }
}

// MARK: - Repositories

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
            ThemedForm {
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
