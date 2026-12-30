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
    @State private var tab = AppTab.library
    @State private var updates = 0

    enum AppTab: Hashable { case library, updates, browse, history, more }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "books.vertical.fill", value: .library) { LibraryScreen { tab = .browse } }
            Tab("Updates", systemImage: "sparkles", value: .updates) { UpdatesScreen() }.badge(updates)
            Tab("Browse", systemImage: "safari.fill", value: .browse) { BrowseScreen() }
            Tab("History", systemImage: "clock.fill", value: .history) { HistoryScreen() }
            Tab("More", systemImage: "ellipsis", value: .more) { MoreScreen() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(app.preferences.accent.color)
        .overlay(alignment: .top) { NoticeView() }
        .overlay { if app.lock.isLocked || (app.preferences.appLock && phase != .active) { LockedView() } }
        .preferredColorScheme(app.preferences.theme.colorScheme)
        .observing($updates) { try LibraryStore.unseenUpdates($0) }
    }
}

private struct NoticeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let notice = app.notice {
                Label(notice.text, systemImage: notice.symbol)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .padding(.horizontal, 20).padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.notice = nil }
                    .task(id: notice.id) {
                        AccessibilityNotification.Announcement(notice.text).post()
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled, app.notice?.id == notice.id { app.notice = nil }
                    }
            }
        }
        .animation(.snappy, value: app.notice)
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
