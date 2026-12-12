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
    @EnvironmentObject private var preferences: Preferences
    /// What the page offers before anything is typed, built off the main
    /// thread from the whole catalogue: the best-rated apps, and one tile per
    /// category.
    @State private var suggested: [BrowseApp] = []
    @State private var browse: [DiscoverTab.CategoryBucket] = []
    /// The tile that was tapped. The tiles are buttons driving one hidden
    /// link rather than links themselves: a `NavigationLink` inside a list
    /// row draws the row's disclosure chevron beside every grid.
    @State private var openedCategory: DiscoverTab.CategoryBucket?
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
                    landing
                } else {
                    results
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.large)
            // Always shown: on a tab that exists to search, a field hidden
            // until the list is pulled down looked like no field at all.
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search")
            .onSubmit(of: .search) { remember(searchText) }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onChange(of: query) { _ in runSearch() }
            .task(id: landingKey) {
                // `.task` runs again every time the tab appears, not only when
                // its id changes, so without this every visit to Search
                // re-sorted the whole catalogue it had already sorted.
                guard landingKey != builtLandingKey else { return }
                // Until the catalogue has been read, what Discover saved last
                // time is a truer landing than the "nothing here" state an
                // empty catalogue would draw.
                if builtLandingKey == nil, suggested.isEmpty, browse.isEmpty,
                   let saved = await DiscoverFeedSnapshot.loaded(),
                   suggested.isEmpty, browse.isEmpty {
                    suggested = Array(saved.essentials.prefix(5))
                    browse = saved.categories
                }
                guard sources.hasLoadedApps else { return }
                await buildLanding()
                if !Task.isCancelled { builtLandingKey = landingKey }
            }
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

    private struct LandingKey: Equatable {
        let apps: Int
        let revision: Int
        let resolved: Int
    }

    private var landingKey: LandingKey {
        LandingKey(apps: sources.apps.count, revision: sources.revision,
                   resolved: categories.revision)
    }

    /// The key the landing was last built for. See the `.task` above.
    @State private var builtLandingKey: LandingKey?

    private func buildLanding() async {
        let apps = sources.apps
        let resolved = categories.resolved
        guard !apps.isEmpty else {
            suggested = []
            browse = []
            return
        }
        let (top, buckets) = await Task.detached(priority: .userInitiated) { () -> ([BrowseApp], [DiscoverTab.CategoryBucket]) in
            let catalogue = DiscoverFeedBuilder.catalogue(apps: apps, featuredIDs: [])
            let slices = DiscoverFeedBuilder.build(
                DiscoverFeedInputs(all: catalogue.all, featured: [], resolved: resolved, chartPositions: [:]))
            return (Array(slices.essentials.prefix(5)), slices.categories)
        }.value
        guard !Task.isCancelled else { return }
        suggested = top
        browse = buckets
    }

    /// What Search shows before a letter is typed: recent searches, a few
    /// well-known apps, and every category as a tile - the App Store's own
    /// Search page, in the same order.
    private var landing: some View {
        List {
            if !recents.isEmpty {
                Section {
                    ForEach(recents, id: \.self) { term in
                        Button {
                            searchText = term
                        } label: {
                            Label(term, systemImage: "clock")
                                .foregroundStyle(Color.primary)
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

            if !suggested.isEmpty {
                Section {
                    ForEach(suggested) { item in
                        ZStack {
                            NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                                .opacity(0)
                            AppRow(browseApp: item)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                } header: {
                    Text("Suggested").font(.title3.bold()).textCase(nil).foregroundStyle(.primary)
                }
            }

            let tiles = preferences.chipCategories(browse, name: \.name, count: { $0.count })
            if !tiles.isEmpty {
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())],
                              spacing: 12) {
                        ForEach(tiles) { bucket in
                            Button {
                                openedCategory = bucket
                            } label: {
                                CategoryTile(name: bucket.name, count: bucket.count)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 90, trailing: 16))
                    .listRowSeparator(.hidden)
                } header: {
                    Text("Browse").font(.title3.bold()).textCase(nil).foregroundStyle(.primary)
                }
            }

            // Zero-size and invisible; pushes whichever tile was tapped.
            NavigationLink(isActive: Binding(get: { openedCategory != nil },
                                            set: { if !$0 { openedCategory = nil } })) {
                if let openedCategory {
                    CategoryAppsView(title: openedCategory.name, apps: openedCategory.apps)
                }
            } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

            if recents.isEmpty && suggested.isEmpty && browse.isEmpty
                && (!sources.apps.isEmpty || (!sources.sources.isEmpty && !sources.hasLoadedApps)) {
                // The catalogue is being sorted; say so rather than showing an
                // empty state that is untrue a few seconds later.
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.top, 40)
                .listRowSeparator(.hidden)
            } else if recents.isEmpty && suggested.isEmpty && browse.isEmpty {
                EmptyStateView(icon: "magnifyingglass",
                               title: "Search",
                               message: "Find an app across every source you have added.")
                    .listRowSeparator(.hidden)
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
