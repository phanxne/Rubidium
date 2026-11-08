//
//  DiscoverSearchView.swift
//  Rubidium
//
//  The App Store's Search tab: on iOS 26 search is its own tab at the trailing
//  end of the tab bar, and tapping it morphs the bar into the search field.
//  Results are the same catalogue-wide rows Discover shows when searching.
//

import SwiftUI

struct DiscoverSearchView: View {

    @EnvironmentObject private var sources: SourceStore

    @State private var searchText = ""

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavStack {
            Group {
                if query.isEmpty {
                    EmptyStateView(icon: "magnifyingglass",
                                   title: "Search",
                                   message: "Find an app across every source you have added.")
                } else {
                    results
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.large)
        }
        .searchable(text: $searchText, prompt: "Search")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    @ViewBuilder private var results: some View {
        let found = sources.aggregatedApps(searchText: query)
        if found.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(query)\".")
        } else {
            List {
                ForEach(found) { item in
                    ZStack {
                        NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                            .opacity(0)
                        AppRow(browseApp: item)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            }
            .listStyle(.plain)
        }
    }
}
