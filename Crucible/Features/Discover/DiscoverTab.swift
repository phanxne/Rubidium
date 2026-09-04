//
//  DiscoverTab.swift
//  Rubidium
//
//  The app's landing tab: a browsable feed rather than a file browser.
//
//  Repositories are plumbing. Making the first decision "which repo?" asks the
//  user to know something they have no way to know yet, so this tab leads with
//  what the App Store leads with - what rates highly, what everyone has, what
//  changed recently, what charts, and the categories underneath it all - plus
//  the one axis the App Store has no equivalent for: what a modified build
//  actually unlocks.
//

import SwiftUI

struct DiscoverTab: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var categories: AppCategoryStore

    @State private var searchText = ""
    @State private var feed = Feed()

    /// The feed's slow parts, resolved once per refresh rather than per body.
    ///
    /// Bucketing by category means asking AppCategoryStore about every app in
    /// what can be a 15,000-row repository; doing that on each body pass would
    /// make every scroll frame pay for it.
    private struct Feed {
        var all: [BrowseApp] = []
        var featured: [BrowseApp] = []
        var recent: [BrowseApp] = []
        var hero = Hero()
        /// Most-rated on the App Store: the apps nearly everyone has.
        var essentials: [BrowseApp] = []
        /// Placing in Apple's live top-free chart for their genre.
        var popular: [(app: BrowseApp, position: Int)] = []
        var healthFitness: [BrowseApp] = []
        var social: [BrowseApp] = []
        var unlocked: [UnlockBucket] = []
        var categories: [CategoryBucket] = []
    }

    private struct Hero {
        var title = ""
        var subtitle = ""
        var apps: [BrowseApp] = []
    }

    struct CategoryBucket: Identifiable {
        let name: String
        let apps: [BrowseApp]
        var id: String { name }
    }

    struct UnlockBucket: Identifiable {
        let unlock: ModUnlock
        let apps: [BrowseApp]
        var id: String { unlock.rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Moved here from the repositories tab: an expiring
                // certificate breaks every install, and this is the tab the
                // app opens on. Nobody was going to find it behind a tab they
                // only visit to add a repo.
                CertificateExpiryBanner()

                Group {
                    if sources.sources.isEmpty {
                        emptyState
                    } else if !trimmedQuery.isEmpty {
                        searchResults
                    } else {
                        content
                    }
                }
            }
            .navigationTitle("Discover")
            .searchable(text: $searchText, prompt: "Apps, developers, categories")
            .refreshable {
                await sources.refreshAll(force: true)
                rebuildCatalog()
            }
        }
        .onAppear(perform: rebuildCatalog)
        // Hopped rather than run inline: `@Published` fires on `willSet`, so
        // `sources.apps` still holds the *previous* array inside this closure
        // and rebuilding from it would show the catalogue as it was before the
        // refresh. The same note is on RootTabView's own subscriptions.
        .onReceive(sources.$apps) { _ in
            Task { @MainActor in rebuildCatalog() }
        }
        // Only the derived slices, never the whole catalogue - see
        // `rebuildDerived`.
        .onReceive(categories.$revision) { _ in rebuildDerived() }
    }

    // MARK: Feed

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if !feed.hero.apps.isEmpty { featuredSection }
                if !feed.essentials.isEmpty { essentialsSection }
                if !feed.recent.isEmpty { recentSection }
                if !feed.popular.isEmpty { popularSection }
                if !feed.healthFitness.isEmpty { healthSection }
                if !feed.social.isEmpty { socialSection }
                ForEach(feed.unlocked) { bucket in unlockedSection(bucket) }
                if !feed.categories.isEmpty { categoriesSection }
            }
            .padding(.top, 12)
            // The tab bar floats over the content, so the last row needs room
            // to clear it rather than sliding underneath.
            .padding(.bottom, 90)
        }
    }

    /// What leads the feed, and what to call it.
    ///
    /// Repositories can nominate featured apps, and when one does that is the
    /// most editorial signal available. Most publish an empty list, so the
    /// fallback is the highest-rated apps Apple actually has ratings for -
    /// still real data, just measured rather than chosen.
    private func makeHero(from all: [BrowseApp], featured: [BrowseApp]) -> Hero {
        if !featured.isEmpty {
            return Hero(title: "Featured", subtitle: "Picked by repositories", apps: featured)
        }

        let rated = all.compactMap { app -> (BrowseApp, Double)? in
            guard let metadata = categories.metadata(for: app.app.bundleIdentifier),
                  let rating = metadata.averageUserRating,
                  // A 5.0 from eleven people is not a better app than a 4.7
                  // from a million; require enough votes for the score to mean
                  // something.
                  (metadata.userRatingCount ?? 0) >= 5_000
            else { return nil }
            return (app, rating)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(10)
        .map(\.0)

        return Hero(title: "Highly Rated",
                    subtitle: "Top scores on the App Store",
                    apps: Array(rated))
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverPlainHeader(title: feed.hero.title, subtitle: feed.hero.subtitle)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(feed.hero.apps) { item in
                        NavigationLink {
                            AppDetailView(browseApp: item)
                        } label: {
                            FeaturedAppCard(browseApp: item,
                                            title: categories.displayName(for: item.app),
                                            subtitle: developer(for: item),
                                            caption: caption(for: item),
                                            iconURL: categories.iconURL(for: item.app))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Who made it. Apple's answer first: a repo's own `subtitle` is usually
    /// the curator's signature and a list of injected tweaks rather than a
    /// developer ("@Sa1y0miii | [untitled] Min.iOS:14"), which is noise under
    /// a hero card.
    private func developer(for item: BrowseApp) -> String? {
        categories.metadata(for: item.app.bundleIdentifier)?.artistName
            ?? item.app.developerName
    }

    /// The small line above a hero card's name: its rating when one is known,
    /// otherwise the repository that carries it.
    private func caption(for item: BrowseApp) -> String {
        if let rating = categories.metadata(for: item.app.bundleIdentifier)?.averageUserRating {
            return String(format: "★ %.1f · %@", rating, categories.category(for: item.app))
        }
        return item.sourceName
    }

    private var essentialsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "App Essentials", subtitle: "What everyone has") {
                CategoryAppsView(title: "App Essentials", apps: feed.essentials)
            }
            rail(Array(feed.essentials.prefix(15))) { item in
                ratingsDetail(for: item)
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Recently Updated", subtitle: "Fresh builds") {
                CategoryAppsView(title: "Recently Updated",
                                 apps: Array(feed.all.prefix(200)))
            }
            rail(feed.recent) { item in
                item.app.latestVersion.map { "\($0.displayVersion) · \(item.sourceName)" }
            }
        }
    }

    private var popularSection: some View {
        let ranked = feed.popular
        return VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Popular Apps", subtitle: "Charting on the App Store now") {
                CategoryAppsView(title: "Popular Apps", apps: ranked.map(\.app))
            }
            rail(Array(ranked.prefix(15).map(\.app))) { item in
                let position = ranked.first { $0.app.id == item.id }?.position
                return position.map { "#\($0) · \(categories.category(for: item.app))" }
            }
        }
    }

    private var healthSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Essential Health & Fitness Apps",
                                  subtitle: "Move, sleep, track") {
                CategoryAppsView(title: "Health & Fitness", apps: feed.healthFitness)
            }
            rail(Array(feed.healthFitness.prefix(15))) { ratingsDetail(for: $0) }
        }
    }

    private var socialSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Essential Social Apps",
                                  subtitle: "Where everyone is") {
                CategoryAppsView(title: "Social", apps: feed.social)
            }
            rail(Array(feed.social.prefix(15))) { ratingsDetail(for: $0) }
        }
    }

    private func unlockedSection(_ bucket: UnlockBucket) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: bucket.unlock.title,
                                  subtitle: "\(bucket.apps.count) builds") {
                CategoryAppsView(title: bucket.unlock.title, apps: bucket.apps)
            }
            rail(Array(bucket.apps.prefix(15))) { item in
                item.app.developerName ?? item.sourceName
            }
        }
    }

    /// "12M ratings · Photo & Video", the line the essentials-style rails use.
    private func ratingsDetail(for item: BrowseApp) -> String? {
        guard let metadata = categories.metadata(for: item.app.bundleIdentifier) else { return nil }
        let genre = metadata.primaryGenreName
        guard let count = metadata.userRatingCount, count > 0 else { return genre }
        return "\(Self.compactCount(count)) ratings · \(genre)"
    }

    private static func compactCount(_ count: Int) -> String {
        switch count {
        case 0..<1_000: return "\(count)"
        case 1_000..<1_000_000:
            let thousands = (Double(count) / 1_000).rounded()
            return thousands >= 1_000
                ? String(format: "%.1fM", Double(count) / 1_000_000)
                : String(format: "%.0fK", thousands)
        default: return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverPlainHeader(title: "Browse by Category")

            // Two rows deep and scrolling sideways rather than a full-width
            // grid: the grid pushed every section above it off the screen on a
            // catalogue with twenty-odd categories, and this is the last
            // section rather than a destination in its own right.
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(64), spacing: 10),
                                 GridItem(.fixed(64), spacing: 10)],
                          spacing: 10) {
                    ForEach(feed.categories) { bucket in
                        NavigationLink {
                            CategoryAppsView(title: bucket.name, apps: bucket.apps)
                        } label: {
                            CategoryTile(name: bucket.name, count: bucket.apps.count)
                                .frame(width: 210)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 138)
        }
    }

    /// A paged rail of app rows, three to a column - the App Store's own shape
    /// for "a lot of apps in one swipe", including its snap.
    private func rail(_ apps: [BrowseApp],
                      detail: @escaping (BrowseApp) -> String?) -> some View {
        PagedRail(items: apps) { item in
            ZStack {
                NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                    .opacity(0)
                RailAppRow(browseApp: item,
                           title: categories.displayName(for: item.app),
                           detail: detail(item),
                           iconURL: categories.iconURL(for: item.app))
            }
        }
    }

    // MARK: Search

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResults: some View {
        let results = sources.aggregatedApps(searchText: trimmedQuery)
        return Group {
            if results.isEmpty {
                EmptyStateView(icon: "magnifyingglass",
                               title: "No matches",
                               message: "Nothing matches \"\(trimmedQuery)\".")
            } else {
                List {
                    Text("\(results.count) app\(results.count == 1 ? "" : "s")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

                    ForEach(results) { item in
                        ZStack {
                            NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                                .opacity(0)
                            AppRow(browseApp: item)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }

                    Color.clear
                        .frame(height: 70)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                }
                .listStyle(.plain)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Nothing to Discover Yet")
                .font(.title3.bold())
            Text("Add a repository in Browse and its apps show up here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Building

    /// The slices that only move when the catalogue itself does: deduping
    /// every repository's apps and re-sorting the result is the expensive
    /// half, and background metadata resolution cannot change its outcome.
    private func rebuildCatalog() {
        feed.all = sources.aggregatedApps()
        feed.featured = sources.featuredApps()
        feed.recent = Array(feed.all.prefix(9))
        feed.unlocked = makeUnlockBuckets(from: feed.all)
        rebuildDerived()

        // Seed the metadata every section below is built out of. The whole
        // catalogue, not a prefix: lookups go out batched now, so this is
        // ~36 requests for a 15,000-listing repo rather than one per app, and
        // anything less leaves the genre rails and category tiles drawing
        // from a small arbitrary sample of the catalogue. Repeat calls queue
        // nothing once resolved and misses are remembered.
        categories.ensureResolving(feed.all, limit: 4_000)
        // Charts otherwise only get fetched as a side effect of a fresh
        // metadata lookup, so a launch served entirely from the cache would
        // never place a single app.
        categories.ensureResolvingCharts(for: feed.all)
    }

    /// The slices that background resolution *does* move: which apps lead,
    /// which chart, which genre rail they fall into, and which category tile.
    ///
    /// Split from `rebuildCatalog` so a batch of resolutions costs a dictionary
    /// lookup per app and a sort over the few that survive it, rather than a
    /// fresh dedupe and a 15,000-element re-sort.
    private func rebuildDerived() {
        feed.hero = makeHero(from: feed.all, featured: feed.featured)
        feed.popular = makeCharts(from: feed.all)
        feed.essentials = mostRated(feed.all)
        feed.healthFitness = mostRated(feed.all, inGenre: "Health & Fitness")
        feed.social = mostRated(feed.all, inGenre: "Social Networking")

        var buckets: [String: [BrowseApp]] = [:]
        for app in feed.all {
            buckets[categories.category(for: app.app), default: []].append(app)
        }
        feed.categories = buckets.keys.sorted { lhs, rhs in
            // "Other" is where everything unrecognised lands, so it is the
            // least useful tile and belongs last regardless of alphabet.
            if lhs == AppCategorizer.fallback { return false }
            if rhs == AppCategorizer.fallback { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }.map { CategoryBucket(name: $0, apps: buckets[$0] ?? []) }
    }

    /// Only apps that genuinely place in Apple's public top-free chart for
    /// their genre. Most of a sideload repo does not chart at all, and an
    /// invented rank would be worse than an absent section.
    private func makeCharts(from all: [BrowseApp]) -> [(app: BrowseApp, position: Int)] {
        all
            .compactMap { app in
                categories.chartPosition(for: app.app.bundleIdentifier)
                    .map { (app: app, position: $0) }
            }
            .sorted { $0.position < $1.position }
    }

    /// Most-rated first, optionally within one genre.
    ///
    /// Genre membership is tested against the full `genres` list rather than
    /// `primaryGenreName`, because Apple's primary genre is frequently not the
    /// one a person would look under: Instagram is filed Photo & Video and
    /// TikTok is Entertainment, so a "Social" rail keyed to the primary genre
    /// omits the two apps it most obviously exists to show.
    private func mostRated(_ all: [BrowseApp], inGenre genre: String? = nil) -> [BrowseApp] {
        all.compactMap { app -> (BrowseApp, Int)? in
            guard let metadata = categories.metadata(for: app.app.bundleIdentifier),
                  let count = metadata.userRatingCount, count > 0
            else { return nil }
            if let genre, !metadata.genres.contains(genre), metadata.primaryGenreName != genre {
                return nil
            }
            return (app, count)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(60)
        .map(\.0)
    }

    /// Rails for what a modified build unlocks - the one axis here with no App
    /// Store equivalent. Only tiers with enough builds to fill a rail appear.
    private func makeUnlockBuckets(from all: [BrowseApp]) -> [UnlockBucket] {
        var buckets: [ModUnlock: [BrowseApp]] = [:]
        for app in all {
            guard let unlock = ModUnlock.detect(in: app.app) else { continue }
            buckets[unlock, default: []].append(app)
        }
        return buckets
            .filter { $0.value.count >= 9 }
            .sorted { $0.value.count > $1.value.count }
            .prefix(3)
            .map { UnlockBucket(unlock: $0.key, apps: $0.value) }
    }
}
