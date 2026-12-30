import LibraryKit
import SourceKit
import SwiftUI
import UniformTypeIdentifiers

struct MoreScreen: View {
    @Environment(AppModel.self) private var app
    @State private var queue: [FeedItem] = []

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $app.preferences.incognito) { Label("Incognito", systemImage: "eyeglasses") }
                } footer: { Text("While this is on, reading isn't saved to history, progress or servers.") }
                Section {
                    link("Downloads", "arrow.down.circle.fill", detail: queue.isEmpty ? nil : "\(queue.count)") { DownloadsScreen() }
                    link("Statistics", "chart.bar.fill") { StatsScreen() }
                }
                Section {
                    link("Appearance", "paintbrush.fill") { AppearanceScreen() }
                    link("Reader", "book.pages.fill") { ReaderDefaultsScreen() }
                    link("Library and Updates", "books.vertical.fill") { LibrarySettingsScreen() }
                    link("Privacy", "hand.raised.fill") { PrivacyScreen() }
                }
                Section {
                    link("MangaDex", SourceKind.mangaDex.symbol) { MangaDexScreen() }
                    link("Servers", "server.rack", detail: app.servers.isEmpty ? nil : "\(app.servers.count)") { ServersScreen() }
                    link("AniList", "chart.line.uptrend.xyaxis", detail: app.tracker.userName) { AniListScreen() }
                }
                Section {
                    link("Backup and Restore", "externaldrive.fill") { BackupScreen() }
                    link("Storage", "internaldrive.fill") { StorageScreen() }
                    link("About", "info.circle.fill") { AboutScreen() }
                }
            }
            .navigationTitle("More")
            .themedBackground()
        }
        .observing($queue) { try LibraryStore.downloadQueue($0) }
    }

    private func link(_ title: String, _ symbol: String, detail: String? = nil, @ViewBuilder to screen: @escaping () -> some View) -> some View {
        NavigationLink { screen().themedBackground() } label: {
            LabeledContent { if let detail { Text(detail) } } label: { Label(title, systemImage: symbol) }
        }
    }
}

// MARK: - Appearance

enum AppIconChoice: String, CaseIterable {
    case standard = "AppIcon", ink = "AppIconInk", ocean = "AppIconOcean", matcha = "AppIconMatcha"

    var name: String {
        switch self {
        case .standard: "Sunset"
        case .ink: "Ink"
        case .ocean: "Ocean"
        case .matcha: "Matcha"
        }
    }
}

struct AppearanceScreen: View {
    @Environment(AppModel.self) private var app
    @State private var icon = AppIconChoice(rawValue: UIApplication.shared.alternateIconName ?? "AppIcon") ?? .standard

    var body: some View {
        @Bindable var app = app
        Form {
            Section("Theme") {
                Picker("Theme", selection: $app.preferences.theme) { ForEach(Theme.allCases, id: \.self) { Text($0.name).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 12) {
                    ForEach(Accent.allCases, id: \.self) { accent in
                        Button { app.preferences.accent = accent } label: {
                            Circle().fill(accent.color).frame(width: 40, height: 40)
                                .overlay { if app.preferences.accent == accent { Image(systemName: "checkmark").font(.headline).foregroundStyle(.background) } }
                        }
                        .buttonStyle(.plain).accessibilityLabel(accent.name)
                        .accessibilityAddTraits(app.preferences.accent == accent ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
                Toggle("Match colors to covers", isOn: $app.preferences.coverColors)
            } header: { Text("Color") } footer: { Text("Manga pages take their colors from the cover.") }
            Section("App icon") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 14) {
                    ForEach(AppIconChoice.allCases, id: \.self) { choice in
                        Button { select(choice) } label: {
                            VStack(spacing: 7) {
                                Image("\(choice.rawValue)Preview").resizable().frame(width: 62, height: 62)
                                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.tint, lineWidth: icon == choice ? 3 : 0).padding(-3) }
                                Text(choice.name).font(.caption)
                            }
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(icon == choice ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Appearance").navigationBarTitleDisplayMode(.inline)
    }

    private func select(_ choice: AppIconChoice) {
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(choice == .standard ? nil : choice.rawValue)
                icon = choice
            } catch { app.show(error) }
        }
    }
}

// MARK: - Reader and library

struct ReaderDefaultsScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                ReaderSettingsFields(settings: $app.preferences.reader)
            } header: { Text("Pages") } footer: { Text("Automatic follows the direction each manga was made for. You can also change these for a single manga while reading.") }
            Section("Screen") { ReaderScreenFields(preferences: $app.preferences) }
        }
        .navigationTitle("Reader").navigationBarTitleDisplayMode(.inline)
    }
}

struct LibrarySettingsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var editsCategories = false

    var body: some View {
        @Bindable var app = app
        Form {
            Section("Library") {
                Picker("Layout", selection: $app.preferences.libraryLayout) { ForEach(LibraryLayout.allCases, id: \.self) { Text($0.name).tag($0) } }
                Toggle("Show unread count", isOn: $app.preferences.showUnreadBadges)
                Toggle("Show download count", isOn: $app.preferences.showDownloadBadges)
                Button("Edit Categories") { editsCategories = true }
            }
            Section {
                Toggle("Check in the background", isOn: $app.preferences.refreshesInBackground)
                Toggle("Notify me about new chapters", isOn: Binding(get: { app.preferences.notifiesAboutUpdates }, set: { setNotifications($0) }))
                    .disabled(!app.preferences.refreshesInBackground)
            } header: { Text("Updates") } footer: { Text("iOS decides when background checks run, so they can be hours apart.") }
            Section("Downloads") {
                Toggle("Download on Wi-Fi only", isOn: $app.preferences.downloadsOnWiFiOnly)
                    .onChange(of: app.preferences.downloadsOnWiFiOnly) { app.downloads.resume() }
                Toggle("Download new chapters", isOn: $app.preferences.downloadsNewChapters)
                Toggle("Delete chapters after reading", isOn: $app.preferences.deletesAfterReading)
            }
        }
        .navigationTitle("Library and Updates").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editsCategories) { CategoryEditor() }
    }

    private func setNotifications(_ on: Bool) {
        guard on else { app.preferences.notifiesAboutUpdates = false; return }
        Task {
            if await LibraryUpdater.requestNotifications() { app.preferences.notifiesAboutUpdates = true } else {
                app.show("Allow notifications for Tsuzuki in the Settings app first.", symbol: "bell.slash.fill")
            }
        }
    }
}

struct PrivacyScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                Toggle("Lock Tsuzuki", isOn: Binding(get: { app.preferences.appLock }, set: { on in
                    // Confirm both ways, so nobody else can turn the lock off, and a lock that can't open is never set.
                    Task { if await AppLock.confirm(on ? "Turn on the app lock" : "Turn off the app lock") { app.preferences.appLock = on } }
                }))
                .disabled(!AppLock.isAvailable)
            } footer: {
                Text(AppLock.isAvailable ? "Asks for Face ID, Touch ID or your passcode, and hides your library in the app switcher."
                    : "Set a device passcode to use this.")
            }
        }
        .navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sources

struct MangaDexScreen: View {
    @Environment(AppModel.self) private var app
    private static let languages = ["en", "es", "es-la", "fr", "de", "it", "pt", "pt-br", "ru", "pl", "tr", "ar", "id", "vi", "th", "zh", "zh-hk", "ja", "ko", "uk", "nl", "cs", "hu", "ro"]

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Toggle("Use smaller images", isOn: $app.preferences.mangaDex.dataSaver)
            } footer: { Text("Compressed pages load faster and use less data.") }
            Section("Content") {
                Toggle("Suggestive", isOn: rating(.suggestive))
                Toggle("Erotica", isOn: rating(.erotica))
            }
            Section("Chapter languages") {
                ForEach(Self.languages, id: \.self) { code in
                    Toggle(name(code), isOn: Binding(get: { app.preferences.mangaDex.languages.contains(code) }, set: { on in
                        var chosen = app.preferences.mangaDex.languages
                        if on { chosen.append(code) } else { chosen.removeAll { $0 == code } }
                        // Without a language there would be no chapters at all.
                        if !chosen.isEmpty { app.preferences.mangaDex.languages = chosen }
                    }))
                }
            }
        }
        .navigationTitle("MangaDex").navigationBarTitleDisplayMode(.inline)
    }

    private func rating(_ rating: ContentRating) -> Binding<Bool> {
        Binding(get: { app.preferences.mangaDex.ratings.contains(rating) }, set: { on in
            if on { app.preferences.mangaDex.ratings.insert(rating) } else { app.preferences.mangaDex.ratings.remove(rating) }
        })
    }

    private func name(_ code: String) -> String {
        switch code {
        case "es-la": "Spanish (Latin America)"
        case "zh": "Chinese (Simplified)"
        case "zh-hk": "Chinese (Traditional)"
        default: Locale.current.localizedString(forIdentifier: code) ?? code
        }
    }
}

struct ServersScreen: View {
    @Environment(AppModel.self) private var app
    @State private var form: FormRequest?
    @State private var removing: Server?

    private struct FormRequest: Identifiable { let id = UUID(); let kind: SourceKind; let server: Server? }

    var body: some View {
        List {
            if !app.servers.isEmpty {
                Section("Connected") {
                    ForEach(app.servers) { server in
                        Button { form = FormRequest(kind: server.kind, server: server) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(server.name).foregroundStyle(Color.primary)
                                    Text(server.url.absoluteString).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                                }
                            } icon: { Image(systemName: server.kind.symbol) }
                        }
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { removing = server }.tint(.red) }
                    }
                }
            }
            Section {
                add(.suwayomi, "Runs Tachiyomi extensions on your computer")
                add(.komga, "Your own comics and manga")
                add(.kavita, "Your own comics, manga and books")
            } header: { Text("Add a server") } footer: { Text("Your phone needs to be able to reach the server, for example on the same Wi-Fi network.") }
        }
        .navigationTitle("Servers").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { ServerForm(kind: $0.kind, server: $0.server) }
        .confirmationDialog("Remove \(removing?.name ?? "server")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { server in
            Button("Remove", role: .destructive) { Task { await app.removeServer(server) } }
        } message: { _ in Text("Its manga stay in your library, but can't load until you add the server again. Downloads still work.") }
    }

    private func add(_ kind: SourceKind, _ caption: String) -> some View {
        Button { form = FormRequest(kind: kind, server: nil) } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(kind.name).foregroundStyle(Color.primary)
                    Text(caption).font(.caption).foregroundStyle(Color.secondary)
                }
            } icon: { Image(systemName: kind.symbol) }
        }
    }
}

private struct ServerForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let kind: SourceKind
    let server: Server?

    @State private var name = ""
    @State private var address = ""
    @State private var usesKey = true
    @State private var key = ""
    @State private var user = ""
    @State private var password = ""
    @State private var isChecking = false
    @State private var problem: String?

    private var url: URL? { ServerAddress.parse(address) }
    private var login: ServerLogin {
        if kind == .kavita || (kind == .komga && usesKey) { return .apiKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return user.isEmpty && password.isEmpty ? .none : .password(user: user, password: password)
    }

    private var isComplete: Bool {
        guard url != nil else { return false }
        return switch login {
        case .apiKey(let key): !key.isEmpty
        case .none: kind == .suwayomi
        case .password(let user, _): !user.isEmpty
        }
    }

    private var example: String {
        switch kind {
        case .suwayomi: "192.168.1.20:4567"
        case .komga: "192.168.1.20:25600"
        default: "192.168.1.20:5000"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(example, text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Address")
                    TextField("Name (optional)", text: $name)
                } header: { Text("Server") } footer: {
                    if let url, ServerAddress.isExposed(url) {
                        Label("This address isn't encrypted, so others on the way could see your sign-in. Use https if the server supports it.",
                              systemImage: "lock.open.fill").foregroundStyle(.orange)
                    }
                }
                Section {
                    if kind == .komga {
                        Picker("Sign in with", selection: $usesKey) { Text("API key").tag(true); Text("Password").tag(false) }.pickerStyle(.segmented)
                    }
                    if kind == .kavita || (kind == .komga && usesKey) {
                        SecureField(kind == .kavita ? "Auth key" : "API key", text: $key)
                    } else {
                        TextField("User name", text: $user).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                    }
                } header: { Text("Sign-in") } footer: { Text(help) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
            .disabled(isChecking)
            .navigationTitle(kind.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isChecking { ProgressView() } else { Button("Connect", action: connect).disabled(!isComplete) }
                }
            }
        }
        .interactiveDismissDisabled(isChecking)
        .onAppear(perform: fill)
    }

    private var help: String {
        switch kind {
        case .suwayomi: "Leave these empty if your server doesn't ask for a sign-in."
        case .komga: "Create an API key in Komga under My Account, API Keys."
        default: "Create an auth key in Kavita under User Settings, Manage Auth Keys."
        }
    }

    private func fill() {
        guard let server, address.isEmpty else { return }
        (name, address) = (server.name, server.url.absoluteString)
        switch AppModel.login(for: server.id) {
        case .none: break
        case .apiKey(let saved): key = saved
        case .password(let savedUser, let savedPassword): (user, password, usesKey) = (savedUser, savedPassword, false)
        }
    }

    private func connect() {
        guard let url else { return }
        isChecking = true
        problem = nil
        let title = name.trimmingCharacters(in: .whitespaces)
        Task {
            defer { isChecking = false }
            do {
                try await app.addServer(kind: kind, name: title.isEmpty ? kind.name : title, url: url, login: login, replacing: server)
                dismiss()
            } catch { problem = error.explanation }
        }
    }
}

struct AniListScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var token = ""
    @State private var isChecking = false

    var body: some View {
        @Bindable var app = app
        Form {
            if let name = app.tracker.userName {
                Section { LabeledContent("Signed in as", value: name) } footer: {
                    Text("Open a manga and tap Track to link it. Finishing a chapter then updates your list.")
                }
                Section { Button("Sign Out", role: .destructive) { app.tracker.signOut() } }
            } else {
                Section {
                    Link("Open AniList Developer Settings", destination: URL(string: "https://anilist.co/settings/developer")!)
                    TextField("Client ID", text: $app.preferences.aniListClientID).keyboardType(.numberPad)
                } header: { Text("Step 1: create a client") } footer: {
                    Text("Create a client with any name and this redirect URL: https://anilist.co/api/v2/oauth/pin. Then enter its ID here.")
                }
                Section {
                    Button("Sign In on AniList") { if let url = AniList.signInPage(clientID: app.preferences.aniListClientID) { openURL(url) } }
                        .disabled(AniList.signInPage(clientID: app.preferences.aniListClientID) == nil)
                    SecureField("Paste the code here", text: $token)
                    Button { connect() } label: { if isChecking { ProgressView() } else { Text("Connect") } }.disabled(token.isEmpty || isChecking)
                } header: { Text("Step 2: sign in") } footer: { Text("AniList shows a code after you approve. It's stored in this device's Keychain.") }
            }
        }
        .navigationTitle("AniList").navigationBarTitleDisplayMode(.inline)
    }

    private func connect() {
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                try await app.tracker.signIn(token: token)
                token = ""
            } catch { app.show(error) }
        }
    }
}

// MARK: - Data

struct DownloadsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var queue: [FeedItem]?

    var body: some View {
        List {
            if app.downloads.isWaitingForWiFi { Label("Waiting for Wi-Fi", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary) }
            ForEach(queue ?? []) { item in
                HStack(spacing: 14) {
                    CoverView(cover: item.manga.cover, source: item.manga.source, width: 44, cornerRadius: 7).frame(width: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.manga.title).font(.body.weight(.medium)).lineLimit(1)
                        Text(caption(item)).font(.caption).foregroundStyle(item.download?.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        if let download = item.download, download.state == .running {
                            ProgressView(value: Double(download.finishedPages), total: Double(max(1, download.totalPages)))
                        }
                    }
                    if item.download?.state == .failed {
                        Button("Retry", systemImage: "arrow.clockwise") { Task { await app.downloads.add([item.chapter]) } }
                            .labelStyle(.iconOnly).buttonStyle(.bordered)
                    }
                }
            }
            .onDelete { offsets in
                let chapters = offsets.compactMap { queue?[$0].chapter }
                Task { await app.downloads.remove(chapters) }
            }
            .onMove { from, to in
                guard var order = queue else { return }
                order.move(fromOffsets: from, toOffset: to)
                queue = order
                Task { try? await app.store.reorderDownloads(order.map(\.id)) }
            }
        }
        .overlay {
            if queue?.isEmpty == true {
                ContentUnavailableView("No downloads waiting", systemImage: "arrow.down.circle", description: Text("Chapters you download appear here until they finish."))
            }
        }
        .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if queue?.isEmpty == false {
                ToolbarItem { EditButton() }
                ToolbarItem {
                    Button(app.downloads.isPaused ? "Resume" : "Pause", systemImage: app.downloads.isPaused ? "play.fill" : "pause.fill") {
                        if app.downloads.isPaused { app.downloads.resumeAll() } else { app.downloads.pause() }
                    }
                }
            }
        }
        .observing($queue) { try LibraryStore.downloadQueue($0) }
    }

    private func caption(_ item: FeedItem) -> String {
        guard let download = item.download else { return item.chapter.name }
        return switch download.state {
        case .running where download.totalPages > 0: "\(item.chapter.name) · \(download.finishedPages) of \(download.totalPages) pages"
        case .failed: download.error ?? "Failed"
        default: item.chapter.name
        }
    }
}

struct StorageScreen: View {
    @Environment(AppModel.self) private var app
    @State private var cacheSize: Int?
    @State private var saved: [FeedItem]?
    @State private var confirmsDelete = false

    private var groups: [(manga: Manga, items: [FeedItem], bytes: Int)] {
        Dictionary(grouping: saved ?? [], by: \.manga.id).values
            .map { ($0[0].manga, $0, $0.reduce(0) { $0 + ($1.download?.bytes ?? 0) }) }.sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Image cache", value: cacheSize.map(size) ?? "…")
                Button("Clear Image Cache") {
                    Task {
                        await app.images.clear()
                        cacheSize = await app.images.diskUsage()
                    }
                }
            } footer: { Text("Cached images are fetched again when needed. Downloads aren't affected.") }
            Section("Downloads") {
                if groups.isEmpty { Text("Nothing downloaded").foregroundStyle(.secondary) }
                ForEach(groups, id: \.manga.id) { group in
                    LabeledContent {
                        Text(size(group.bytes))
                    } label: {
                        Text(group.manga.title)
                        Text(group.items.count == 1 ? "1 chapter" : "\(group.items.count) chapters")
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove(group.items.map(\.chapter)) } }
                    }
                }
                if !groups.isEmpty { Button("Delete All Downloads", role: .destructive) { confirmsDelete = true } }
            }
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { Task { await app.downloads.remove((saved ?? []).map(\.chapter)) } }
        } message: { Text("Your library and reading progress are kept.") }
        .navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
        .task { cacheSize = await app.images.diskUsage() }
        .observing($saved) { try LibraryStore.savedDownloads($0) }
    }

    private func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }
}

struct BackupFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupScreen: View {
    @Environment(AppModel.self) private var app
    @State private var file: BackupFile?
    @State private var isImporting = false
    @State private var pending: Backup?
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                Button("Create a Backup", systemImage: "square.and.arrow.up", action: create)
            } footer: { Text("Saves your library, progress, categories, history, server addresses and settings. Passwords, keys and downloaded chapters aren't included.") }
            Section {
                Button("Restore from a Backup", systemImage: "square.and.arrow.down") { isImporting = true }
            } footer: { Text("Restoring adds to what's here. Nothing is removed.") }
            if isWorking { ProgressView() }
        }
        .disabled(isWorking)
        .navigationTitle("Backup and Restore").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } }), document: file, contentType: .json,
                      defaultFilename: "Tsuzuki \(Date().formatted(.iso8601.year().month().day()))") { result in
            if case .success = result { app.show("Backup saved.") }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { read($0) }
        .alert("Restore this backup?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { backup in
            Button("Cancel", role: .cancel) {}
            Button("Restore") { restore(backup) }
        } message: { backup in
            Text("Made \(backup.createdAt.formatted(date: .long, time: .shortened)), with \(backup.manga.filter(\.inLibrary).count) manga in the library.")
        }
    }

    private func create() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let settings = try JSONEncoder().encode(app.preferences)
                file = BackupFile(data: try await app.store.makeBackup(settings: settings).encoded())
            } catch { app.show(error) }
        }
    }

    private func read(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            pending = try Backup.decode(Data(contentsOf: url))
        } catch { app.show(error) }
    }

    private func restore(_ backup: Backup) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await app.store.restore(backup)
                if let settings = backup.settings {
                    var restored = Preferences.decode(settings)
                    restored.appLock = app.preferences.appLock // A backup must not lock or unlock the app.
                    app.preferences = restored
                }
                app.show("Backup restored.")
            } catch { app.show(error) }
        }
    }
}

struct AboutScreen: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image("AppIconPreview").resizable().frame(width: 88, height: 88).clipShape(.rect(cornerRadius: 20, style: .continuous))
                    Text("Tsuzuki").font(.title2.weight(.bold))
                    Text("Version \(version)").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section("Credits") {
                Link("MangaDex", destination: URL(string: "https://mangadex.org")!)
                Text("Chapters come from MangaDex and the scanlation groups named beside them.").font(.footnote).foregroundStyle(.secondary)
                Link("GRDB", destination: URL(string: "https://github.com/groue/GRDB.swift")!)
            }
            Section { Link("Source Code", destination: URL(string: "https://github.com/Bypse/tsuzuki")!) } footer: {
                Text("Tsuzuki isn't affiliated with MangaDex, Suwayomi, Komga, Kavita or AniList.")
            }
        }
        .navigationTitle("About").navigationBarTitleDisplayMode(.inline)
    }
}
