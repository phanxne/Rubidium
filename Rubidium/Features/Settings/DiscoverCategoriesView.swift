//
//  DiscoverCategoriesView.swift
//  Rubidium
//
//  Which category chips Discover shows along its top, and in what order.
//

import SwiftUI

struct DiscoverCategoriesView: View {

    @EnvironmentObject private var preferences: Preferences

    /// What the list shows, held so a drag can reorder it before it is saved.
    @State private var order: [String] = []

    var body: some View {
        List {
            Section {
                ForEach(order, id: \.self) { name in
                    HStack(spacing: 12) {
                        CategoryIcon(category: name, size: 20, columnWidth: 40)
                        Text(name)
                        Spacer()
                        Toggle("", isOn: visibility(of: name))
                            .labelsHidden()
                    }
                }
                .onMove { source, destination in
                    order.move(fromOffsets: source, toOffset: destination)
                    preferences.categoryOrder = order
                }
            } footer: {
                Text("Until you reorder them, categories are listed busiest first. Drag to set your own order. Chips appear along the top of Discover in this order; a category with no apps in your repositories is left out whatever its switch says.")
            }

            Section {
                Button("Reset to Busiest First", role: .destructive) {
                    preferences.resetCategories()
                    order = preferences.orderedCategories
                }
            }
        }
        .navigationTitle("Discover Categories")
        .navigationBarTitleDisplayMode(.inline)
        // Always in edit mode: the drag handles are the point of the screen.
        .environment(\.editMode, .constant(.active))
        .onAppear { order = preferences.orderedCategories }
    }

    private func visibility(of name: String) -> Binding<Bool> {
        Binding(
            get: { !preferences.hiddenCategories.contains(name) },
            set: { isShown in
                if isShown {
                    preferences.hiddenCategories.remove(name)
                } else {
                    preferences.hiddenCategories.insert(name)
                }
            })
    }
}
