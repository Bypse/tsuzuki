import LibraryKit
import SourceKit
import SwiftUI

struct CategoryEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var categories: [LibraryCategory] = []
    @State private var newName = ""
    @State private var smart: LibraryCategory?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($categories) { $category in
                        HStack {
                            TextField("Name", text: $category.name)
                            if category.rule != nil {
                                Button("Change what's in \(category.name)", systemImage: "sparkles") { smart = category }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 44, height: 32)
                            }
                        }
                    }
                        .onDelete { categories.remove(atOffsets: $0) }
                        .onMove { categories.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        TextField("New category", text: $newName).onSubmit(add)
                        Button("Add", systemImage: "plus.circle.fill", action: add).labelStyle(.iconOnly).disabled(trimmed.isEmpty)
                    }
                    Button("New Smart Category", systemImage: "sparkles") { smart = LibraryCategory(name: "", position: categories.count, rule: SmartRule()) }
                } footer: { Text("Deleting a category keeps its manga in your library. Smart categories fill themselves, for example with everything you've almost finished.") }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark", action: save) }
            }
        }
        .task { categories = (try? await app.store.read { try LibraryStore.categories($0) }) ?? [] }
        .sheet(item: $smart) { category in
            SmartCategoryEditor(category: category) { changed in
                if let index = categories.firstIndex(where: { $0.id == changed.id }) { categories[index] = changed } else { categories.append(changed) }
            }
        }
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

    /// Smart categories fill themselves, so nothing can be put in them.
    private var manual: [LibraryCategory]? { categories?.filter { $0.rule == nil } }

    var body: some View {
        NavigationStack {
            Group {
                if manual?.isEmpty == true {
                    ContentUnavailableView {
                        Label("No categories yet", systemImage: "folder")
                    } description: { Text("Categories split your library into shelves.") } actions: {
                        Button("Create a Category") { isEditing = true }.buttonStyle(.glassProminent)
                    }
                } else {
                    List(manual ?? []) { category in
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

extension SmartRule.Condition {
    var name: String {
        switch self {
        case .unread: "Has unread chapters"
        case .notStarted: "Not started"
        case .almostFinished: "Almost finished"
        case .caughtUp: "All caught up"
        case .notReadLately: "Not opened in a month"
        case .addedLately: "Added in the last month"
        case .newChapters: "New chapter this week"
        case .downloaded: "Has downloads"
        case .completed: "Finished series"
        }
    }
}

/// Chooses what a category that fills itself contains.
struct SmartCategoryEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let category: LibraryCategory
    let onSave: (LibraryCategory) -> Void

    @State private var name: String
    @State private var rule: SmartRule
    @State private var items: [ShelfItem] = []

    init(category: LibraryCategory, onSave: @escaping (LibraryCategory) -> Void) {
        (self.category, self.onSave) = (category, onSave)
        _name = State(initialValue: category.name)
        _rule = State(initialValue: category.rule ?? SmartRule())
    }

    /// Used when no name is typed.
    private var suggestion: String {
        SmartRule.Condition.allCases.first(where: rule.conditions.contains)?.name ?? rule.genre ?? rule.sourceID.map { app.sourceName(SourceID(rawValue: $0)) } ?? "Name"
    }

    var body: some View {
        let genres = Set(items.flatMap(\.manga.genres) + [rule.genre].compactMap(\.self)).sorted()
        let sources = Set(items.map(\.manga.sourceID) + [rule.sourceID].compactMap(\.self)).sorted()
        NavigationStack {
            ThemedForm {
                Section { TextField(suggestion, text: $name) } header: { Text("Name") }
                Section {
                    ForEach(SmartRule.Condition.allCases, id: \.self) { condition in
                        Toggle(condition.name, isOn: Binding(get: { rule.conditions.contains(condition) }, set: { on in
                            if on { rule.conditions.insert(condition) } else { rule.conditions.remove(condition) }
                        }))
                    }
                    Picker("Genre", selection: $rule.genre) {
                        Text("Any").tag(String?.none)
                        ForEach(genres, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Picker("Source", selection: $rule.sourceID) {
                        Text("Any").tag(String?.none)
                        ForEach(sources, id: \.self) { Text(app.sourceName(SourceID(rawValue: $0))).tag(Optional($0)) }
                    }
                } header: { Text("Show manga that match all of these") } footer: {
                    let count = items.count { rule.matches($0) }
                    Text(rule.isEmpty ? "Turn on at least one." : count == 1 ? "1 manga matches now." : "\(count) manga match now.")
                }
            }
            .navigationTitle("Smart Category").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        var changed = category
                        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        (changed.name, changed.rule) = (typed.isEmpty ? suggestion : typed, rule)
                        onSave(changed)
                        dismiss()
                    }
                    .disabled(rule.isEmpty)
                }
            }
        }
        .observing($items) { try LibraryStore.library($0) }
    }
}
