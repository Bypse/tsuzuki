import SourceKit
import SwiftUI

struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: any MangaSource
    @State var filters: [SourceFilter]
    @Binding var defaults: [SourceFilter]?
    let apply: ([SourceFilter]) -> Void
    @State private var problem: (any Error)?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let problem { ProblemView(error: problem) { self.problem = nil; attempt += 1 } } else if defaults == nil {
                    ProgressView()
                } else if filters.isEmpty {
                    ContentUnavailableView("No filters", systemImage: "slider.horizontal.3", description: Text("This source doesn't offer any."))
                } else {
                    Form { ForEach($filters) { FilterRow(filter: $0) } }
                }
            }
            .navigationTitle("Filters").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Reset") { filters = defaults ?? [] }.disabled(filters == defaults ?? []) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", systemImage: "checkmark") { apply(filters); dismiss() }.disabled(defaults == nil)
                }
            }
        }
        .task(id: attempt) {
            guard defaults == nil else { return }
            do {
                let loaded = try await source.filters()
                defaults = loaded
                if filters.isEmpty { filters = loaded }
            } catch { if !error.isCancellation { problem = error } }
        }
    }
}

private struct FilterRow: View {
    @Binding var filter: SourceFilter

    var body: some View {
        switch filter.control {
        case .header: Text(filter.name).font(.footnote).foregroundStyle(.secondary)
        case .separator: EmptyView()
        case .toggle(let on): Toggle(filter.name, isOn: Binding(get: { on }, set: { filter.control = .toggle($0) }))
        case .text(let text): TextField(filter.name, text: Binding(get: { text }, set: { filter.control = .text($0) }))
        case .triState(let state):
            Button {
                filter.control = .triState(state == .ignore ? .include : state == .include ? .exclude : .ignore)
            } label: {
                HStack {
                    Text(filter.name).foregroundStyle(Color.primary)
                    Spacer()
                    switch state {
                    case .ignore: Image(systemName: "circle").foregroundStyle(.tertiary)
                    case .include: Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                    case .exclude: Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                }
            }
            .accessibilityValue(state == .ignore ? "Any" : state == .include ? "Included" : "Excluded")
        case .select(let options, let index):
            Picker(filter.name, selection: Binding(get: { index }, set: { filter.control = .select(options: options, index: $0) })) {
                ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
            }
        case .sort(let options, let index, let ascending):
            Section(filter.name.isEmpty ? "Sort" : filter.name) {
                Picker("Sort by", selection: Binding(get: { index }, set: { filter.control = .sort(options: options, index: $0, ascending: ascending) })) {
                    ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
                }
                Toggle("Ascending", isOn: Binding(get: { ascending }, set: { filter.control = .sort(options: options, index: index, ascending: $0) }))
            }
        case .group(let members):
            DisclosureGroup {
                ForEach(members.indices, id: \.self) { index in
                    FilterRow(filter: Binding(get: { members[index] }, set: { new in
                        var updated = members
                        updated[index] = new
                        filter.control = .group(updated)
                    }))
                }
            } label: {
                let count = members.filter(\.isSet).count
                HStack {
                    Text(filter.name)
                    Spacer()
                    if count > 0 { Badge(text: "\(count)").accessibilityLabel("\(count) set") }
                }
            }
        }
    }
}

private extension SourceFilter {
    var isSet: Bool {
        switch control {
        case .toggle(let on): on
        case .triState(let state): state != .ignore
        case .text(let text): !text.isEmpty
        default: false
        }
    }
}
