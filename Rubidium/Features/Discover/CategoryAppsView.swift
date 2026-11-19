//
//  CategoryAppsView.swift
//  Rubidium
//
//  One category's apps, pushed from the Discover feed's category grid or a
//  section's "See All".
//

import SwiftUI

struct CategoryAppsView: View {

    let title: String
    /// Resolved once by the caller rather than recomputed here: deriving a
    /// category means asking AppCategoryStore about every app in a 15,000-row
    /// repository, which is not something to redo on every body pass.
    let apps: [BrowseApp]

    @EnvironmentObject private var categories: AppCategoryStore
    @State private var searchText = ""
    @State private var filter: AppFilter?

    private var results: [BrowseApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let searched = query.isEmpty ? apps : apps.filter {
            $0.app.name.localizedCaseInsensitiveContains(query)
            || ($0.app.developerName ?? "").localizedCaseInsensitiveContains(query)
        }
        guard let filter else { return searched }
        return filter.apply(to: searched, context: filterContext(for: categories))
    }

    var body: some View {
        List {
            FilterBar(count: results.count, selection: $filter)

            ForEach(results) { item in
                ZStack {
                    NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                        .opacity(0)
                    AppRow(browseApp: item)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            // The tab bar floats over the list rather than insetting it, so
            // the last row needs something below it to scroll clear of.
            Color.clear
                .frame(height: 70)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
        }
        .listStyle(.plain)
        .searchable(text: $searchText, prompt: "Search \(title)")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // Rows now render `categories.displayName`/`iconURL`, which resolve
        // to something real only once queued - `rebuild()` on Discover's own
        // feed only seeds its own front page, not every category's full list.
        .onAppear { categories.ensureResolving(apps) }
    }
}
