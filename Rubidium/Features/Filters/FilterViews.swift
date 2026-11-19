//
//  FilterViews.swift
//  Rubidium
//
//  Building, saving and applying app filters: the menu that sits above a list,
//  the editor for one filter, and the screen that manages the saved ones.
//

import SwiftUI

// MARK: - Applying

/// What a list needs to apply a filter to its apps.
@MainActor
func filterContext(for categories: AppCategoryStore) -> FilterContext {
    FilterContext(category: { categories.category(for: $0) },
                  metadata: { categories.metadata(for: $0) })
}

// MARK: - The bar above a list

/// "12 apps" on the left and the filter menu on the right, as the first row of
/// a list that can be filtered.
struct FilterBar: View {

    let count: Int
    @Binding var selection: AppFilter?

    @EnvironmentObject private var store: FilterStore
    @State private var editing: AppFilter?
    @State private var managing = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(count) app\(count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let selection {
                    Text(count == 0 ? "\(selection.name) · nothing matches" : selection.name)
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }
            Spacer(minLength: 8)
            menu
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .sheet(item: $editing) { draft in
            CustomFilterSheet(draft: draft) { applied in
                selection = applied
            }
        }
        .sheet(isPresented: $managing) {
            NavStack { FilterPresetsView() }
        }
    }

    private var menu: some View {
        Menu {
            Section("Filters") {
                ForEach(store.presets) { preset in
                    Button {
                        selection = preset
                    } label: {
                        if selection?.id == preset.id {
                            Label(preset.name, systemImage: "checkmark")
                        } else {
                            Text(preset.name)
                        }
                    }
                }
            }
            Section {
                Button {
                    editing = selection ?? AppFilter(name: "Custom")
                } label: {
                    Label("Custom Filter…", systemImage: "slider.horizontal.3")
                }
                Button {
                    managing = true
                } label: {
                    Label("Manage Filters…", systemImage: "list.bullet")
                }
                if selection != nil {
                    Button(role: .destructive) {
                        selection = nil
                    } label: {
                        Label("Clear Filter", systemImage: "xmark.circle")
                    }
                }
            }
        } label: {
            Image(systemName: selection == nil
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
                .font(.title3)
        }
        .accessibilityLabel("Filter")
    }
}

// MARK: - One rule

private struct FilterRuleRow: View {

    @Binding var rule: FilterRule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Field", selection: fieldBinding) {
                    ForEach(FilterField.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                if rule.field.operators.count > 1 {
                    Picker("Condition", selection: $rule.op) {
                        ForEach(rule.field.operators) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                Spacer(minLength: 0)
            }

            if rule.op.takesValue {
                valueEditor
            }
            if rule.isInvalid {
                Text("That pattern is not valid, so this rule matches nothing.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }

    /// Changing the field resets the condition and value, which only made sense
    /// for the old one.
    private var fieldBinding: Binding<FilterField> {
        Binding(get: { rule.field },
                set: { field in
                    guard field != rule.field else { return }
                    rule.field = field
                    rule.op = field.operators[0]
                    rule.value = field.defaultValue
                })
    }

    @ViewBuilder private var valueEditor: some View {
        switch rule.field.kind {
        case .text:
            TextField(rule.op == .matches ? "Pattern" : "Text", text: $rule.value)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
        case .number, .date:
            TextField(rule.field.kind == .date ? "Days" : "Number", text: $rule.value)
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
        case .choice:
            Picker("Value", selection: $rule.value) {
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        case .flag:
            EmptyView()
        }
    }

    private var choices: [String] {
        switch rule.field {
        case .unlock:   return ["None"] + ModUnlock.allCases.map(\.rawValue)
        case .category: return CategoryStyle.defaultOrder + [AppCategorizer.fallback]
        default:        return []
        }
    }
}

// MARK: - Editing one filter

/// The rules, the match mode and the sort of one filter.
struct FilterEditorForm: View {

    @Binding var filter: AppFilter

    var body: some View {
        Section("Name") {
            TextField("Name", text: $filter.name)
        }

        Section {
            ForEach($filter.rules) { $rule in
                FilterRuleRow(rule: $rule)
            }
            .onDelete { filter.rules.remove(atOffsets: $0) }

            Button {
                filter.rules.append(FilterRule())
            } label: {
                Label("Add Rule", systemImage: "plus.circle.fill")
            }

            if filter.rules.count > 1 {
                Picker("Match", selection: $filter.match) {
                    ForEach(FilterMatch.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        } header: {
            Text("Rules")
        } footer: {
            Text("A rule with nothing filled in is ignored. Text is matched without regard to case or accents.")
        }

        Section("Sort") {
            Picker("Sort by", selection: $filter.sortKey) {
                ForEach(SortKey.allCases) { Text($0.title).tag($0) }
            }
            if filter.sortKey != .none {
                let labels = filter.sortKey.orderLabels
                Picker("Order", selection: $filter.ascending) {
                    if filter.sortKey == .name {
                        Text(labels.ascending).tag(true)
                        Text(labels.descending).tag(false)
                    } else {
                        Text(labels.descending).tag(false)
                        Text(labels.ascending).tag(true)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

/// A filter built on the spot, optionally kept as a preset.
struct CustomFilterSheet: View {

    @State var draft: AppFilter
    let onApply: (AppFilter?) -> Void

    @EnvironmentObject private var store: FilterStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            Form {
                FilterEditorForm(filter: $draft)

                Section {
                    Button("Save as Preset") {
                        var saved = draft
                        saved.id = UUID()
                        store.add(saved)
                        onApply(saved)
                        dismiss()
                    }
                    .disabled(draft.isEmpty)
                }
            }
            .navigationTitle("Custom Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(draft.isEmpty ? nil : draft)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Managing the saved ones

struct FilterPresetsView: View {

    @EnvironmentObject private var store: FilterStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(store.presets) { preset in
                    NavigationLink {
                        PresetEditor(presetID: preset.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name)
                            Text(preset.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .contextMenu {
                        Button {
                            store.duplicate(preset)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) {
                            store.delete(preset)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                .onDelete { store.delete(at: $0) }
                .onMove { store.move(from: $0, to: $1) }
            } footer: {
                if store.presets.isEmpty {
                    Text("No saved filters. Add one with the plus button, or bring the starter set back below.")
                } else {
                    Text("Every filter, the starter ones included, can be edited, reordered and deleted.")
                }
            }

            Section {
                Button("Restore Starter Filters") { store.restoreStarterSet() }
            }
        }
        .navigationTitle("Filters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack {
                    EditButton()
                    Button {
                        store.add(AppFilter(name: "New Filter"))
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Filter")
                }
            }
        }
    }
}

private struct PresetEditor: View {

    let presetID: UUID
    @EnvironmentObject private var store: FilterStore
    @State private var filter = AppFilter()
    @State private var loaded = false

    var body: some View {
        Form {
            FilterEditorForm(filter: $filter)
        }
        .navigationTitle(filter.name.isEmpty ? "Filter" : filter.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded, let found = store.presets.first(where: { $0.id == presetID }) else { return }
            filter = found
            loaded = true
        }
        // Saved as it changes: there is nothing to forget to confirm.
        .onChange(of: filter) { updated in
            guard loaded else { return }
            store.update(updated)
        }
    }
}
