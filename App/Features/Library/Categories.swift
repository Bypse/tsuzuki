import LibraryKit
import SwiftUI

struct CategoryEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var categories: [LibraryCategory] = []
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($categories) { $category in TextField("Name", text: $category.name) }
                        .onDelete { categories.remove(atOffsets: $0) }
                        .onMove { categories.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        TextField("New category", text: $newName).onSubmit(add)
                        Button("Add", systemImage: "plus.circle.fill", action: add).labelStyle(.iconOnly).disabled(trimmed.isEmpty)
                    }
                } footer: { Text("Deleting a category keeps its manga in your library.") }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark", action: save) }
            }
        }
        .task { categories = (try? await app.store.read { try LibraryStore.categories($0) }) ?? [] }
    }

    private var trimmed: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmed.isEmpty else { return }
        categories.append(LibraryCategory(name: trimmed, position: categories.count))
        newName = ""
    }

    private func save() {
        add()
        let saved = categories.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        Task {
            do {
                try await app.store.saveCategories(saved)
                dismiss()
            } catch { app.show(error) }
        }
    }
}

struct CategoryPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let mangaIDs: [String]
    var onDone: () -> Void = {}
    @State private var categories: [LibraryCategory]?
    @State private var chosen: Set<String> = []
    @State private var isEditing = false

    var body: some View {
        NavigationStack {
            Group {
                if categories?.isEmpty == true {
                    ContentUnavailableView {
                        Label("No categories yet", systemImage: "folder")
                    } description: { Text("Categories split your library into shelves.") } actions: {
                        Button("Create a Category") { isEditing = true }.buttonStyle(.glassProminent)
                    }
                } else {
                    List(categories ?? []) { category in
                        Toggle(category.name, isOn: Binding(
                            get: { chosen.contains(category.id) },
                            set: { if $0 { chosen.insert(category.id) } else { chosen.remove(category.id) } }))
                    }
                }
            }
            .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        Task {
                            do {
                                try await app.store.setCategories(chosen, for: mangaIDs)
                                onDone()
                                dismiss()
                            } catch { app.show(error) }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $isEditing) { CategoryEditor() }
        .observing($categories) { try LibraryStore.categories($0) }
        .task {
            // Start from what every chosen manga already shares.
            let all = (try? await app.store.read { try LibraryStore.memberships($0) }) ?? [:]
            let sets = mangaIDs.map { all[$0] ?? [] }
            chosen = sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }
        }
    }
}
