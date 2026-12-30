import SwiftUI

@main
struct TsuzukiApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Library", systemImage: "books.vertical.fill") { StarterScreen(title: "Library") }
            Tab("Updates", systemImage: "sparkles") { StarterScreen(title: "Updates") }
            Tab("Browse", systemImage: "safari.fill") { StarterScreen(title: "Browse") }
            Tab("History", systemImage: "clock.fill") { StarterScreen(title: "History") }
            Tab("More", systemImage: "ellipsis") { StarterScreen(title: "More") }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

private struct StarterScreen: View {
    let title: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Tsuzuki is installed", systemImage: "checkmark.seal.fill",
                                   description: Text("This is the first test build. Reading features come next."))
                .navigationTitle(title)
        }
    }
}
