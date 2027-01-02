import LibraryKit
import SourceKit
import SwiftUI

@main
struct TsuzukiApp: App {
    @State private var app: AppModel
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
        let app = DemoMode.isOn ? DemoMode.makeApp() : AppModel.live()
        #else
        let app = AppModel.live()
        #endif
        if app.preferences.appLock { app.lock.lock() }
        _app = State(initialValue: app)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .task { await app.start() }
                .onOpenURL { app.offerImport([$0]) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .background:
                if app.preferences.appLock { app.lock.lock() }
                app.updater.schedule()
            case .active:
                app.downloads.resume()
                Task {
                    await app.lock.unlock()
                    await app.syncProgress()
                    await app.opened()
                }
            default: break
            }
        }
        .backgroundTask(.appRefresh(LibraryUpdater.taskID)) { await app.updater.runInBackground() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var tab: AppTab?
    @State private var updates = 0

    private var selection: Binding<AppTab> { Binding(get: { tab ?? app.preferences.startTab }, set: { tab = $0 }) }

    private func label(_ tab: AppTab) -> some View { Label(tab.name, systemImage: tab.symbol) }

    var body: some View {
        TabView(selection: selection) {
            Tab(value: .library) { LibraryScreen { tab = .browse } } label: { label(.library) }
            Tab(value: .updates) { UpdatesScreen() } label: { label(.updates) }.badge(updates)
            Tab(value: .browse) { BrowseScreen() } label: { label(.browse) }.badge(app.extensions.updateCount)
            Tab(value: .history) { HistoryScreen() } label: { label(.history) }
            Tab(value: .more) { MoreScreen() } label: { label(.more) }
        }
        .onAppear { if tab == nil { tab = app.preferences.startTab } }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(app.preferences.accent.color)
        .overlay(alignment: .top) { NoticeView() }
        .preferredColorScheme(app.preferences.theme.colorScheme)
        .background { DarkLevel(isBlack: app.preferences.theme == .black) }
        .onChange(of: app.lock.isLocked || (app.preferences.appLock && phase != .active), initial: true) { _, isCovered in
            LockWindow.shared.show(isCovered, app: app)
        }
        .observing($updates) { try LibraryStore.unseenUpdates($0) }
    }
}

/// Makes dark mode a soft charcoal by asking the system for its raised colors everywhere. "True black" keeps the plain ones.
private struct DarkLevel: UIViewRepresentable {
    let isBlack: Bool

    final class Probe: UIView {
        var isBlack = false { didSet { apply() } }
        override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        private func apply() { window?.traitOverrides.userInterfaceLevel = isBlack ? .base : .elevated }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { if view.isBlack != isBlack { view.isBlack = isBlack } }
}

private struct NoticeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let notice = app.notice {
                HStack(spacing: 14) {
                    Label(notice.text, systemImage: notice.symbol).font(.subheadline.weight(.medium))
                    if let undo = notice.undo {
                        Button("Undo") {
                            app.notice = nil
                            Task { do { try await undo() } catch { app.show(error) } }
                        }
                        .font(.subheadline.weight(.bold)).buttonStyle(.plain).foregroundStyle(.tint)
                        .padding(.vertical, 6).contentShape(.rect)
                    }
                }
                    .padding(.horizontal, 18).padding(.vertical, notice.undo == nil ? 12 : 6)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .padding(.horizontal, 20).padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.notice = nil }
                    .task(id: notice.id) {
                        AccessibilityNotification.Announcement(notice.text).post()
                        try? await Task.sleep(for: .seconds(notice.undo == nil ? 4 : 7))
                        if !Task.isCancelled, app.notice?.id == notice.id { app.notice = nil }
                    }
            }
        }
        .animation(.snappy, value: app.notice)
    }
}

/// Covers the whole app, including sheets and the reader, which an overlay would sit behind.
@MainActor
private final class LockWindow {
    static let shared = LockWindow()
    private var window: UIWindow?

    func show(_ isShown: Bool, app: AppModel) {
        guard isShown else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let new = UIWindow(windowScene: scene)
        new.windowLevel = .alert + 1
        new.overrideUserInterfaceStyle = switch app.preferences.theme {
        case .system: .unspecified
        case .light: .light
        case .dark, .black: .dark
        }
        new.traitOverrides.userInterfaceLevel = app.preferences.theme == .black ? .base : .elevated
        new.rootViewController = UIHostingController(rootView: LockedView().environment(app))
        new.makeKeyAndVisible()
        window = new
    }
}

private struct LockedView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(app.preferences.accent.color)
                Text("Tsuzuki is locked").font(.title2.weight(.semibold))
                if app.lock.isLocked {
                    Button("Unlock") { Task { await app.lock.unlock() } }.buttonStyle(.glassProminent).controlSize(.large)
                }
            }
        }
        .tint(app.preferences.accent.color)
        .accessibilityAddTraits(.isModal)
    }
}
