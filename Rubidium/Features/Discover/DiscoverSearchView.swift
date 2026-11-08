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
    /// Recent queries, newest first. WWDC26 "Design intuitive search
    /// experiences": a Search Tab should offer something before the first
    /// keystroke, let recents be deleted one by one, and clear them all.
    @State private var recents: [String] = Self.loadRecents()

    private static let recentsKey = "discover.recentSearches"

    private static func loadRecents() -> [String] {
        UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }

    private func remember(_ term: String) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        recents.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        recents.insert(term, at: 0)
        recents = Array(recents.prefix(10))
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    private func forget(_ offsets: IndexSet) {
        recents.remove(atOffsets: offsets)
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavStack {
            Group {
                if query.isEmpty {
                    if recents.isEmpty {
                        EmptyStateView(icon: "magnifyingglass",
                                       title: "Search",
                                       message: "Find an app across every source you have added.")
                    } else {
                        recentList
                    }
                } else {
                    results
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "Search")
            .onSubmit(of: .search) { remember(searchText) }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
    }

    private var recentList: some View {
        List {
            Section {
                ForEach(recents, id: \.self) { term in
                    Button {
                        searchText = term
                    } label: {
                        Label(term, systemImage: "clock")
                            .foregroundStyle(.primary)
                    }
                }
                .onDelete(perform: forget)
            } header: {
                HStack {
                    Text("Recent Searches")
                    Spacer()
                    Button("Clear") {
                        recents = []
                        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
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
                        NavigationLink(destination: AppDetailView(browseApp: item)
                            .onAppear { remember(query) }) { EmptyView() }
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
