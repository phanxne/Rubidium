//
//  BrowseTab.swift
//  Rubidium
//
//  The systematic half of finding an app, opposite Discover's editorial half.
//
//  Discover is curated and shallow - a front page of a few dozen apps chosen
//  by rating, chart position and recency. This tab is the whole catalogue,
//  organised by the two axes that actually distinguish a sideloading store
//  from the App Store:
//
//   - How many *different* people have modified the same app. One bundle
//     identifier carries hundreds of separately-curated listings (Instagram
//     356 of them), and choosing between those builds is the real decision
//     this app exists to support.
//   - What a build unlocks. Roughly 9,700 of 15,500 listings declare it in
//     free text, and nothing in the App Store has an equivalent - see
//     `ModUnlock`.
//
//  Repositories are not the organising idea here. They are plumbing, and they
//  sit at the bottom behind one row, which is the amount of attention an
//  index deserves once something else has taken over browsing.
//

import SwiftUI

struct BrowseTab: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var categories: AppCategoryStore

    @State private var index = BrowseIndex()
    @State private var searchText = ""
    @State private var addingSource = false

    var body: some View {
        NavigationStack {
            Group {
                if sources.sources.isEmpty {
                    emptyState
                } else if !trimmedQuery.isEmpty {
                    BrowseResultsList(results: sources.aggregatedApps(searchText: trimmedQuery))
                } else {
                    content
                }
            }
            .navigationTitle("Browse")
            .searchable(text: $searchText, prompt: "Search \(index.listingCount) builds")
            .sheet(isPresented: $addingSource) { AddSourceSheet() }
        }
        .onAppear(perform: rebuild)
        // `@Published` fires on willSet, so `sources.apps` still holds the
        // previous array inside this closure - hop before reading it.
        .onReceive(sources.$apps) { _ in
            Task { @MainActor in rebuild() }
        }
        // Most Modded shows App Store names and icons, which arrive later
        // than the catalogue does.
        .onReceive(categories.$revision) { _ in }
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func rebuild() {
        index = BrowseIndex(listings: sources.apps)
        // Seed metadata for the handful of rows actually on screen. The
        // catalogue-wide resolve is Discover's job and is already batched.
        categories.ensureResolving(index.mostModded.prefix(12).map(\.representative))
    }

    // MARK: Feed

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                mostModdedSection
                unlockSection
                catalogueSection
                repositoriesRow
            }
            .padding(.top, 12)
            // The tab bar floats over content rather than insetting it.
            .padding(.bottom, 90)
        }
    }

    // MARK: Most modded

    private var mostModdedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                MostModdedView(entries: index.mostModded)
            } label: {
                BrowseSectionHeader(title: "Most Modded",
                                    subtitle: "Apps with the most builds to choose from")
            }
            .buttonStyle(.plain)

            VStack(spacing: 0) {
                ForEach(index.mostModded.prefix(5)) { entry in
                    NavigationLink {
                        AvailableBuildsView(bundleIdentifier: entry.bundleIdentifier,
                                            title: categories.displayName(for: entry.representative.app))
                    } label: {
                        MostModdedRow(entry: entry)
                    }
                    .buttonStyle(.plain)

                    if entry.id != index.mostModded.prefix(5).last?.id {
                        Divider().padding(.leading, 72)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Unlock buckets

    private var unlockSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            BrowseSectionHeader(title: "By What You Get",
                                subtitle: "What the modder says they unlocked",
                                showsChevron: false)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                ForEach(index.unlocksPresent) { unlock in
                    NavigationLink {
                        BrowseResultsView(title: unlock.title,
                                          filter: BrowseFilter(unlock: unlock))
                    } label: {
                        UnlockTile(unlock: unlock, count: index.unlockCounts[unlock] ?? 0)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Whole catalogue

    private var catalogueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            BrowseSectionHeader(title: "Everything",
                                subtitle: "Filter and sort the whole catalogue",
                                showsChevron: false)

            VStack(spacing: 0) {
                NavigationLink {
                    BrowseResultsView(title: "All Apps", filter: BrowseFilter())
                } label: {
                    BrowseDestinationRow(symbol: "square.stack.3d.up.fill",
                                         title: "All Apps",
                                         detail: "\(index.uniqueAppCount) apps · \(index.listingCount) builds")
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60)

                NavigationLink {
                    BrowseResultsView(title: "Fits This iPhone",
                                      filter: BrowseFilter(compatibleOnly: true))
                } label: {
                    BrowseDestinationRow(symbol: "checkmark.seal.fill",
                                         title: "Fits This iPhone",
                                         detail: "Builds that declare support for iOS \(UIDevice.current.systemVersion)")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Repositories

    private var repositoriesRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                RepositoriesView()
            } label: {
                BrowseDestinationRow(
                    symbol: "globe.desk.fill",
                    title: "Repositories",
                    detail: sources.sources.count == 1
                        ? sources.sources.first?.name ?? ""
                        : "\(sources.sources.count) added")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
    }

    /// Carries its own way out.
    ///
    /// Every route to the repository list lives inside `content`, which only
    /// renders once a repository exists - so without a button here a fresh
    /// install reads "add a repository" with nothing on screen that can add
    /// one, and both other tabs point at this one.
    private var emptyState: some View {
        VStack(spacing: 18) {
            EmptyStateView(icon: "square.stack.3d.up",
                           title: "Nothing to Browse Yet",
                           message: "Add a repository and its whole catalogue shows up here.")
                .fixedSize(horizontal: false, vertical: true)

            Button("Add Repository") { addingSource = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Index

/// The counts the tab is built out of, derived once per catalogue change.
///
/// Every figure here is a fold over all 15,500 listings, which is far too much
/// to redo on a body pass - so this is computed in one place, held in state,
/// and rebuilt only when `SourceStore.apps` actually changes.
struct BrowseIndex {

    struct ModdedApp: Identifiable {
        let bundleIdentifier: String
        /// The listing whose name and icon stand in for the group. Newest
        /// wins, since a dead 2023 listing is a poor face for an app that is
        /// still being rebuilt weekly.
        let representative: BrowseApp
        let buildCount: Int
        var id: String { bundleIdentifier }
    }

    var mostModded: [ModdedApp] = []
    var unlockCounts: [ModUnlock: Int] = [:]
    var listingCount = 0
    var uniqueAppCount = 0

    /// Only the tiers this catalogue actually contains, in declaration order
    /// so the grid does not reshuffle as repositories are added.
    var unlocksPresent: [ModUnlock] {
        ModUnlock.allCases.filter { (unlockCounts[$0] ?? 0) > 0 }
    }

    init() {}

    init(listings: [BrowseApp]) {
        listingCount = listings.count

        var grouped: [String: [BrowseApp]] = [:]
        var unlocks: [ModUnlock: Int] = [:]
        for listing in listings {
            grouped[listing.app.bundleIdentifier, default: []].append(listing)
            if let unlock = ModUnlock.detect(in: listing.app) {
                unlocks[unlock, default: 0] += 1
            }
        }

        unlockCounts = unlocks
        uniqueAppCount = grouped.count
        mostModded = grouped
            .compactMap { bundleIdentifier, builds -> ModdedApp? in
                guard builds.count > 1,
                      let newest = builds.max(by: { Self.date(of: $0) < Self.date(of: $1) })
                else { return nil }
                return ModdedApp(bundleIdentifier: bundleIdentifier,
                                 representative: newest,
                                 buildCount: builds.count)
            }
            .sorted { $0.buildCount > $1.buildCount }
    }

    private static func date(of app: BrowseApp) -> Date {
        app.app.versions.compactMap(\.date).max() ?? .distantPast
    }
}

// MARK: - Filtering

/// A set of narrowing conditions over the catalogue.
///
/// Applied to raw listings rather than to `aggregatedApps`, then deduped
/// afterwards: aggregation keeps one listing per bundle identifier, so
/// filtering it would ask "is the newest Instagram build Premium?" when the
/// question is "does *any* Instagram build unlock Premium?".
struct BrowseFilter: Equatable {
    var unlock: ModUnlock?
    var category: String?
    var compatibleOnly = false
    var sourceID: UUID?

    var isEmpty: Bool {
        unlock == nil && category == nil && !compatibleOnly && sourceID == nil
    }

    func matches(_ listing: BrowseApp, category resolvedCategory: @autoclosure () -> String) -> Bool {
        if let unlock, ModUnlock.detect(in: listing.app) != unlock { return false }
        if let sourceID, listing.sourceID != sourceID { return false }
        if compatibleOnly && listing.app.latestCompatibleVersion == nil { return false }
        if let category, resolvedCategory() != category { return false }
        return true
    }
}
