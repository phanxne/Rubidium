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
    /// Results for the current query, or nil until the first aggregate lands.
    /// Computed off the main actor: aggregating a large catalogue on every
    /// body pass stalled typing.
    @State private var resultList: [BrowseApp]?
    @State private var searchTask: Task<Void, Never>?
    @State private var filter: AppFilter?
    @EnvironmentObject private var categories: AppCategoryStore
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
            .onChange(of: query) { _ in runSearch() }
            // Hopped: `@Published` fires on `willSet`, so `sources.apps` still
            // holds the previous array inside this closure.
            .onReceive(sources.$apps) { _ in
                Task { @MainActor in
                    if !query.isEmpty { runSearch(debounce: false) }
                }
            }
        }
    }

    /// Re-runs the search without blocking the main actor. A newer keystroke
    /// cancels the older pass, and a short delay lets a burst of typing
    /// collapse into one aggregate.
    private func runSearch(debounce: Bool = true) {
        searchTask?.cancel()
        let term = query
        guard !term.isEmpty else {
            resultList = nil
            return
        }
        let apps = sources.apps
        searchTask = Task { @MainActor in
            if debounce {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            let found = await Task.detached(priority: .userInitiated) {
                SourceStore.aggregate(apps, searchText: term)
            }.value
            guard !Task.isCancelled else { return }
            resultList = found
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
        let list = resultList.map { found in
            filter.map { $0.apply(to: found, context: filterContext(for: categories)) } ?? found
        }
        if let found = list, found.isEmpty, filter == nil {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(query)\".")
        } else if let found = list {
            List {
                FilterBar(count: found.count, selection: $filter)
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
        } else {
            Color.clear
        }
    }
}
