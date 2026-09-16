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
    @State private var hasBuilt = false
    @State private var showingRepositories = false

    /// The in-flight rebuilds, held so the next one can cancel them.
    @State private var catalogueRebuild: Task<Void, Never>?
    /// Whether a derived rebuild is in flight, and whether another was asked
    /// for while it ran. See `rebuildDerived`.
    @State private var isRebuildingDerived = false
    @State private var derivedRebuildIsPending = false

    /// What a rail tap pushes.
    ///
    /// Rails cannot host `NavigationLink`s - see `RailAppEntry` - so the rows
    /// report taps and this drives one link on the tab's own body instead.
    @State private var pushedApp: BrowseApp?

    /// Below this many apps there is no feed to build - a rail of two and a
    /// "Browse by Category" strip with one tile in it look broken, not sparse.
    /// A fresh repository with a handful of apps gets a plain list instead.
    private static let smallCatalogue = 12

    /// The feed's slow parts, resolved once per refresh rather than per body.
    ///
    /// Bucketing by category means asking AppCategoryStore about every app in
    /// what can be a 15,000-row repository; doing that on each body pass would
    /// make every scroll frame pay for it.
    private struct Feed {
        var all: [BrowseApp] = []
        var featured: [BrowseApp] = []
        var recent: [BrowseApp] = []
        var hero: [BrowseApp] = []
        /// Most-rated on the App Store: the apps nearly everyone has.
        var essentials: [BrowseApp] = []
        /// Placing in Apple's live top-free chart for their genre.
        var popular: [(app: BrowseApp, position: Int)] = []
        var healthFitness: [BrowseApp] = []
        var social: [BrowseApp] = []
        var unlocked: [UnlockBucket] = []
        var categories: [CategoryBucket] = []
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
        NavStack {
            VStack(spacing: 0) {
                // Moved here from the repositories tab: an expiring
                // certificate breaks every install, and this is the tab the
                // app opens on. Nobody was going to find it behind a tab they
                // only visit to add a repo.
                CertificateExpiryBanner()

                // The header is drawn inside each branch rather than above
                // them, so it scrolls away with the content instead of
                // sitting on top of it - see `header`.
                Group {
                    if sources.sources.isEmpty {
                        emptyState
                    } else if !trimmedQuery.isEmpty {
                        searchResults
                    } else if feed.all.count < Self.smallCatalogue {
                        smallCatalogueList
                    } else {
                        content
                    }
                }
            }
            .background(railDestination)
            // With the header scrolling away and no navigation bar behind it,
            // rows ran straight under the clock. A zero-height strip that
            // ignores the top inset fills exactly the status bar's band, and
            // gives scrolled content the same blur to pass under that a real
            // navigation bar would have.
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .frame(height: 0)
                    .ignoresSafeArea(edges: .top)
            }
            // The title is drawn in `header`, not by the navigation bar. A
            // large title puts the whole feed a nav bar's height further down
            // and strands the Sources button on a row of its own above it;
            // the App Store sits its title and its account button on the same
            // line, hard against the safe area, and that is the space this
            // tab wants back. Nothing a plain modifier offers does both, so
            // the bar goes and the row is drawn by hand.
            .navigationBarHidden(true)
            .sheet(isPresented: $showingRepositories) { RepositoriesSheet() }
            .refreshable {
                await sources.refreshAll(force: true)
            }
        }
        // Only on the *first* appearance. This used to rebuild unconditionally,
        // which meant every switch back to this tab re-deduped and re-sorted
        // fifteen thousand listings and re-bucketed all of them by category
        // before a single frame drew - the whole reason the tab felt slow to
        // open. Nothing can have changed underneath without `sources.$apps`
        // firing, and that is subscribed below.
        // The feed is derived from every enabled repository, so it has to be
        // rebuilt whenever that set changes - a repository added, removed,
        // switched off, or refreshed into new builds. Without this the
        // catalogue is whatever it was at launch, and switching a repository
        // off leaves its apps on screen until the app is killed.
        .onChange(of: sources.revision) { _ in rebuildCatalog() }
        .onAppear {
            if !hasBuilt { rebuildCatalog() }
        }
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

    /// The one link every rail on this page pushes through.
    ///
    /// `navigationDestination` is iOS 16; this is its iOS 15 equivalent, and
    /// the destination is built lazily so a nil selection costs nothing.
    private var railDestination: some View {
        NavigationLink(isActive: Binding(get: { pushedApp != nil },
                                        set: { if !$0 { pushedApp = nil } })) {
            if let pushedApp {
                AppDetailView(browseApp: pushedApp)
            }
        } label: {
            EmptyView()
        }
        .opacity(0)
    }

    /// The tab's own title row and search field.
    ///
    /// Both were the navigation bar's job until the bar started costing more
    /// than it paid for - see `navigationBarHidden` on the body. It is placed
    /// inside each scrolling container rather than above them, so it scrolls
    /// off the way a native large title does.
    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Text("Discover")
                    .font(.largeTitle.bold())
                Spacer(minLength: 8)
                repositoriesButton
            }
            searchField
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    /// `header` as a List row: no separator, no inset, no row background, so
    /// it reads as the same header the ScrollView branch draws.
    private var headerRow: some View {
        header
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search apps", text: $searchText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        // Without a frame the target is the glyph itself,
                        // around 17pt - below even the 28pt absolute floor.
                        // The glyph still draws at its own size.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color(.secondarySystemBackground)))
    }

    /// Repositories, one tap from the front page and nowhere else.
    ///
    /// Not `globe.desk`: that glyph is a globe, and a globe inside the round
    /// button read as a circle drawn inside a circle rather than as an icon.
    private var repositoriesButton: some View {
        Button { showingRepositories = true } label: {
            Image(systemName: "globe.desk")
                .font(.headline)
                .foregroundStyle(.primary)
                // 44pt is the minimum control size; the glyph inside is
                // unchanged, only the region that answers a touch.
                .frame(width: 44, height: 44)
                // A capsule of equal width and height is a circle, and it is
                // the shape the system's own glass controls take - the
                // rounded-rectangle path reads as a squircle at this size.
                .glassPill(interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Repositories")
    }

    // MARK: Feed

    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
            header
            // Every threshold is "enough to fill the shape this section draws"
            // rather than "more than nothing": a three-row paged rail holding
            // two apps, or a two-row category strip holding one tile, reads as
            // a rendering bug on a small repository.
            LazyVStack(alignment: .leading, spacing: 30) {
                // One card is a whole section here, unlike the three-row
                // rails below - so this gates on "any" rather than "enough".
                if !feed.hero.isEmpty { featuredSection }
                if feed.essentials.count >= 3 { essentialsSection }
                if feed.recent.count >= 3 { recentSection }
                if feed.popular.count >= 3 { popularSection }
                if feed.healthFitness.count >= 3 { healthSection }
                if feed.social.count >= 3 { socialSection }
                ForEach(feed.unlocked) { bucket in unlockedSection(bucket) }
                if feed.categories.count >= 4 { categoriesSection }
            }
            .padding(.top, 12)
            // The tab bar floats over the content, so the last row needs room
            // to clear it rather than sliding underneath.
            .padding(.bottom, 90)
            }
        }
    }

    /// Headerless on purpose: the card carries the app's name, category and
    /// Get, so a "Highly Rated" line above it labelled the rail rather than
    /// telling anyone anything, and cost the feed a title's height at the
    /// very top of the screen.
    private var featuredSection: some View {
        // A narrow peek, because this rail's whole job is one card at a time:
        // it should run the full width the safe area allows and show just
        // enough of the next card to say it moves.
        PagedRail(items: feed.hero,
                  rowsPerColumn: 1,
                  peek: 8,
                  rowHeight: 236) { item in
            FeaturedAppCard(browseApp: item,
                            title: categories.displayName(for: item.app),
                            category: categories.category(for: item.app),
                            iconURL: categories.iconURL(for: item.app),
                            onOpen: { pushedApp = item })
        }
    }

    private var essentialsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "App Essentials") {
                CategoryAppsView(title: "App Essentials", apps: feed.essentials)
            }
            rail(Array(feed.essentials.prefix(15)))
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Recently Updated") {
                CategoryAppsView(title: "Recently Updated",
                                 apps: Array(feed.all.prefix(200)))
            }
            rail(feed.recent)
        }
    }

    private var popularSection: some View {
        let ranked = feed.popular
        return VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Popular Apps") {
                CategoryAppsView(title: "Popular Apps", apps: ranked.map(\.app))
            }
            rail(Array(ranked.prefix(15).map(\.app)))
        }
    }

    private var healthSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Essential Health & Fitness Apps") {
                CategoryAppsView(title: "Health & Fitness", apps: feed.healthFitness)
            }
            rail(Array(feed.healthFitness.prefix(15)))
        }
    }

    private var socialSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: "Essential Social Apps") {
                CategoryAppsView(title: "Social", apps: feed.social)
            }
            rail(Array(feed.social.prefix(15)))
        }
    }

    private func unlockedSection(_ bucket: UnlockBucket) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverSectionHeader(title: bucket.unlock.title) {
                CategoryAppsView(title: bucket.unlock.title, apps: bucket.apps)
            }
            rail(Array(bucket.apps.prefix(15)))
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
    ///
    /// Every rail shows the same second line - the app's category - rather
    /// than one framed for its own section. A rail used to explain itself
    /// there ("48.8M ratings", "#3", a version and repo name), which meant
    /// the same app read differently in each rail it appeared in and none of
    /// those lines answered the question a browsing pass actually asks. The
    /// section header already says why the app is in this rail.
    private func rail(_ apps: [BrowseApp]) -> some View {
        // A narrow peek buys the rows width, which is what puts real distance
        // between an app's icon and its Get button instead of crowding them
        // into the same third of the screen.
        PagedRail(items: apps, peek: 8) { item in
            RailAppEntry(browseApp: item,
                         title: categories.displayName(for: item.app),
                         detail: categories.category(for: item.app),
                         iconURL: categories.iconURL(for: item.app),
                         onOpen: { pushedApp = item })
        }
    }

    /// What a repository with a dozen apps gets instead of a front page.
    private var smallCatalogueList: some View {
        List {
            headerRow
            ForEach(feed.all) { item in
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

    // MARK: Search

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResults: some View {
        let results = sources.aggregatedApps(searchText: trimmedQuery)
        return Group {
            if results.isEmpty {
                VStack(spacing: 0) {
                    header
                    EmptyStateView(icon: "magnifyingglass",
                                   title: "No matches",
                                   message: "Nothing matches \"\(trimmedQuery)\".")
                }
            } else {
                List {
                    headerRow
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
        VStack(spacing: 0) {
            header
            emptyStateBody
            Spacer(minLength: 0)
        }
    }

    private var emptyStateBody: some View {
        VStack(spacing: 14) {
            Image(systemName: "text.rectangle.page")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Nothing to Discover Yet")
                .font(.title3.bold())
            Text("Add a source from the button above and its apps show up here.")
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
        hasBuilt = true

        // Snapshotted on the main actor, built off it. See
        // `DiscoverFeedBuilder.catalogue`.
        let apps = sources.apps
        let featuredIDs = sources.sources.map(\.featuredAppIDs)

        catalogueRebuild?.cancel()
        catalogueRebuild = Task { @MainActor in
            let catalogue = await Task.detached(priority: .userInitiated) {
                DiscoverFeedBuilder.catalogue(apps: apps, featuredIDs: featuredIDs)
            }.value

            guard !Task.isCancelled else { return }

            feed.all = catalogue.all
            feed.featured = catalogue.featured
            feed.recent = catalogue.recent
            feed.unlocked = catalogue.unlocked
            rebuildDerived()

            // Seed the metadata every section below is built out of. The whole
            // catalogue, not a prefix: lookups go out batched now, so this is
            // ~36 requests for a 15,000-listing repo rather than one per app,
            // and anything less leaves the genre rails and category tiles
            // drawing from a small arbitrary sample of the catalogue. Repeat
            // calls queue nothing once resolved and misses are remembered.
            categories.ensureResolving(feed.all, limit: 4_000)
            // Charts otherwise only get fetched as a side effect of a fresh
            // metadata lookup, so a launch served entirely from the cache would
            // never place a single app.
            categories.ensureResolvingCharts(for: feed.all)
        }
    }

    /// The slices that background resolution *does* move: which apps lead,
    /// which chart, which genre rail they fall into, and which category tile.
    ///
    /// Split from `rebuildCatalog` so a batch of resolutions costs a dictionary
    /// lookup per app and a sort over the few that survive it, rather than a
    /// fresh dedupe and a 15,000-element re-sort.
    private func rebuildDerived() {
        // Snapshotted here, on the main actor, and handed to a pure builder.
        // Reading the store from the background task instead would hop right
        // back onto the thread this exists to keep free.
        let inputs = DiscoverFeedInputs(all: feed.all,
                                        featured: feed.featured,
                                        resolved: categories.resolved,
                                        chartPositions: categories.chartPositions)

        // Coalesced by queueing, never by cancelling.
        //
        // This used to cancel the outstanding rebuild on every call, which
        // looked like the same thing and was not. Resolving a large repository
        // publishes a batch of metadata every few hundred milliseconds for the
        // better part of a minute, and each batch arrived before the build it
        // triggered had finished - so every build was cancelled by the next
        // one and none of them ever published a slice. Half the feed stayed
        // empty for as long as lookups were streaming in, and a relaunch
        // "fixed" it only because a warm cache resolves in one batch with
        // nothing behind it to do the cancelling.
        //
        // So: one build at a time, and at most one waiting behind it. The
        // in-flight build always finishes and publishes, and the queued one
        // picks up everything that landed while it ran.
        guard !isRebuildingDerived else {
            derivedRebuildIsPending = true
            return
        }
        isRebuildingDerived = true

        Task { @MainActor in
            let slices = await Task.detached(priority: .userInitiated) {
                DiscoverFeedBuilder.build(inputs)
            }.value

            feed.hero = slices.hero
            feed.popular = slices.popular
            feed.essentials = slices.essentials
            feed.healthFitness = slices.healthFitness
            feed.social = slices.social
            feed.categories = slices.categories

            isRebuildingDerived = false
            if derivedRebuildIsPending {
                derivedRebuildIsPending = false
                rebuildDerived()
            }
        }
    }
}
