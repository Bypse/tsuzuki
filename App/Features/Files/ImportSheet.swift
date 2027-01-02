import LibraryKit
import SourceKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks which series new files belong to, then copies them in.
struct ImportSheet: View {
    @Environment(AppModel.self) private var app
    let urls: [URL]
    let close: () -> Void

    @State private var name: String
    @State private var series: [String] = []
    @State private var isWorking = false
    @State private var problem: String?

    init(urls: [URL], series: String?, close: @escaping () -> Void) {
        (self.urls, self.close) = (urls, close)
        _name = State(initialValue: series ?? FileImport.suggestedName(urls))
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("Series name", text: $name).disabled(isWorking)
                    if !series.isEmpty {
                        Menu("Add to a Series You Have") { ForEach(series, id: \.self) { title in Button(title) { name = title } } }.disabled(isWorking)
                    }
                } header: { Text("Series") } footer: { Text("Files with the same series name become its chapters.") }
                Section {
                    ForEach(urls.prefix(20), id: \.self) { Text($0.lastPathComponent).lineLimit(2) }
                    if urls.count > 20 { Text("And \(urls.count - 20) more").foregroundStyle(.secondary) }
                } header: { Text(urls.count == 1 ? "1 file" : "\(urls.count) files") } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) } else { Text("Tsuzuki keeps its own copy. The originals stay where they are.") }
                }
            }
            .navigationTitle("Add to Library").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", action: close).disabled(isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking { ProgressView() } else { Button("Add", systemImage: "checkmark", action: add).disabled(trimmed.isEmpty) }
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .tint(app.preferences.accent.color)
        .task { series = ((try? await app.source(.files)?.browse(.popular, page: 0))?.items ?? []).map(\.id) }
    }

    private func add() {
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                let result = try await app.addFiles(urls, to: trimmed)
                close()
                let count = result.added == 1 ? "Added 1 chapter to \(result.mangaID)." : result.added == 0 ? "\(result.mangaID) already has these files." : "Added \(result.added) chapters to \(result.mangaID)."
                let skipped = result.problems.isEmpty ? "" : " Skipped \(result.problems.count): \(result.problems[0])"
                app.show(count + skipped, symbol: result.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            } catch { problem = error.explanation }
        }
    }

    /// Shows the sheet above whatever is open, even the reader.
    static func present(_ urls: [URL], series: String?, app: AppModel) async {
        // The file picker may still be closing, and at launch there's no window yet.
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(150))
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            guard var top = scene?.windows.first(where: { $0.windowLevel == .normal && $0.rootViewController != nil })?.rootViewController else { continue }
            while let next = top.presentedViewController { top = next }
            guard !top.isBeingDismissed, !top.isBeingPresented, !(top is UIDocumentPickerViewController), top.viewIfLoaded?.window != nil else { continue }
            let host = UIHostingController(rootView: AnyView(EmptyView()))
            host.rootView = AnyView(ImportSheet(urls: urls, series: series) { [weak host] in host?.dismiss(animated: true) }.environment(app))
            host.sheetPresentationController?.detents = [.medium(), .large()]
            top.present(host, animated: true)
            return
        }
    }
}

/// Opens the system's file picker.
struct AddFilesButton: View {
    @Environment(AppModel.self) private var app
    @State private var isPicking = false
    var series: String?
    var title = "Add Files"

    var body: some View {
        Button(title, systemImage: "plus") { isPicking = true }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: FileImport.types, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): app.offerImport(urls, to: series)
                case .failure(let error): app.show(error)
                }
            }
    }
}
