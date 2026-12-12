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
    @EnvironmentObject private var preferences: Preferences

    @State private var searchText = ""
    @State private var feed = FeedValue()
    @State private var hasBuilt = false
    /// Where what is on screen came from. Until a feed exists the page shows
    /// only its title row, never a half-built or empty feed; a saved feed
    /// from the last launch stands in until this launch's own is built.
    private enum FeedOrigin { case none, saved, live }
    @State private var feedOrigin = FeedOrigin.none
    private var feedIsReady: Bool { feedOrigin != .none }
    @State private var showingRepositories = false
    @State private var addingRepository = false

    /// The in-flight rebuilds, held so the next one can cancel them.
    @State private var catalogueRebuild: Task<Void, Never>?
    /// Whether a derived rebuild is in flight, and whether another was asked
    /// for while it ran. See `rebuildDerived`.
    @State private var isRebuildingDerived = false
    @State private var derivedRebuildIsPending = false

    /// The search results for `trimmedQuery`, produced off the main thread.
    ///
    /// Aggregating the whole catalogue is seconds of work on a large repo, so
    /// it cannot sit in `body`, which runs on every keystroke and on every
    /// metadata batch. nil until the first pass for a query has landed.
    @State private var searchResultList: [BrowseApp]?
    @State private var searchTask: Task<Void, Never>?
    @State private var searchFilter: AppFilter?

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
    struct FeedValue {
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

    struct CategoryBucket: Identifiable, Codable {
        let name: String
        let apps: [BrowseApp]
        /// How many apps the category holds. Usually `apps.count`; a saved
        /// feed keeps only the first few apps but the true count, so chips
        /// order the same before the fresh build as after it.
        let count: Int
        var id: String { name }

        init(name: String, apps: [BrowseApp], count: Int? = nil) {
            self.name = name
            self.apps = apps
            self.count = count ?? apps.count
        }
    }

    struct UnlockBucket: Identifiable, Codable {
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

                Group {
                    if sources.sources.isEmpty {
                        emptyState
                    } else if !trimmedQuery.isEmpty {
                        searchResults
                    } else if !feedIsReady {
                        loadingFeed
                    } else if feed.all.count < Self.smallCatalogue {
                        smallCatalogueList
                    } else if #available(iOS 26.0, *) {
                        content
                            // The App Store's soft fade under the status bar only,
                            // not a hard-edged band.
                            .scrollEdgeEffectStyle(.soft, for: .top)
                    } else {
                        content
                    }
                }
            }
            .background(railDestination)
            // The App Store's own shape: a large title that collapses on
            // scroll, an account-style button at its trailing edge, and the
            // system search field.
            .modifier(DiscoverTitleBar(title: "Discover",
                                       trailing: repositoriesButton))
            .modifier(InTabSearch(text: $searchText))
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
        // `sources.revision` moves only together with `sources.apps`, which
        // is subscribed below; reacting to both built every feed twice.
        .onChange(of: trimmedQuery) { _ in runSearch() }
        .onAppear {
            if feedOrigin == .none { restoreSavedFeed() }
            if !hasBuilt { rebuildCatalog() }
        }
        // Hopped rather than run inline: `@Published` fires on `willSet`, so
        // `sources.apps` still holds the *previous* array inside this closure
        // and rebuilding from it would show the catalogue as it was before the
        // refresh. The same note is on RootTabView's own subscriptions.
        .onReceive(sources.$apps) { _ in
            Task { @MainActor in
                rebuildCatalog()
                runSearch(debounce: false)
            }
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

    /// Repositories, one tap from the front page, in the navigation bar where
    /// the App Store keeps its account button.
    private var repositoriesButton: some View {
        Button { showingRepositories = true } label: {
            Image(systemName: CompatibleSymbol.name("globe.desk"))
        }
        .accessibilityLabel("Repositories")
    }

    // MARK: Feed

    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
            if #available(iOS 26.0, *) {
                // The App Store's own title row: the title and the account-style
                // button on one line, scrolling away with the page under the
                // status bar. There is no bar above it.
                DiscoverTitleRow(title: "Discover", trailing: repositoriesButton)
            }
            // Every threshold is "enough to fill the shape this section draws"
            // rather than "more than nothing": a three-row paged rail holding
            // two apps, or a two-row category strip holding one tile, reads as
            // a rendering bug on a small repository.
            LazyVStack(alignment: .leading, spacing: AppStoreMetrics.shelfGap - AppStoreMetrics.lockupRowInset) {
                // One card is a whole section here, unlike the three-row
                // rails below - so this gates on "any" rather than "enough".
                if !preferences.chipCategories(feed.categories, name: \.name, count: { $0.count }).isEmpty {
                    // 12 under the chips against 31 between shelves, as the App Store has it.
                    categoryChips.padding(.bottom, AppStoreMetrics.chipsToContent - (AppStoreMetrics.shelfGap - AppStoreMetrics.lockupRowInset))
                }
                if !feed.hero.isEmpty { featuredSection }
                if feed.essentials.count >= 3 { essentialsSection }
                if feed.recent.count >= 3 { recentSection }
                if feed.popular.count >= 3 { popularSection }
                if feed.healthFitness.count >= 3 { healthSection }
                if feed.social.count >= 3 { socialSection }
                ForEach(feed.unlocked) { bucket in unlockedSection(bucket) }
            }
            .padding(.top, 12)
            // The tab bar floats over the content, so the last row needs room
            // to clear it rather than sliding underneath.
            .padding(.bottom, 90)
            }
        }
    }

    /// The App Store's featured pager: each page is a headline over its card,
    /// and the two swipe together.
    private var featuredSection: some View {
        // A narrow peek, because this rail's whole job is one card at a time:
        // it should run the full width the safe area allows and show just
        // enough of the next card to say it moves.
        // Spacing equal to the side margin, so a card that has paged away sits
        // exactly at the screen edge instead of leaving a sliver of itself
        // in the margin like a chipped corner.
        PagedRail(items: feed.hero,
                  rowsPerColumn: 1,
                  peek: 0,
                  columnSpacing: AppStoreMetrics.railGap,
                  rowHeight: FeaturedAppCard.cardHeight) { item in
            FeaturedAppCard(browseApp: item,
                            title: categories.displayName(for: item.app),
                            category: categories.category(for: item.app),
                            eyebrow: featureEyebrow(for: item),
                            subtitle: featureSubtitle(for: item),
                            rating: categories.metadata(for: item.app.bundleIdentifier)?.averageUserRating,
                            ratingCount: categories.metadata(for: item.app.bundleIdentifier)?.userRatingCount,
                            iconURL: categories.iconURL(for: item.app),
                            onOpen: { pushedApp = item })
        }
    }

    /// The App Store's eyebrow is editorial; the closest honest equivalent
    /// here is what is new about the listing.
    private func featureEyebrow(for item: BrowseApp) -> String {
        if let date = item.app.latestVersion?.date,
           Date().timeIntervalSince(date) < 14 * 24 * 3600 {
            return "Just Updated"
        }
        return "Featured"
    }

    private func featureSubtitle(for item: BrowseApp) -> String? {
        if let subtitle = item.app.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty {
            return subtitle
        }
        return categories.metadata(for: item.app.bundleIdentifier)?.artistName
            ?? item.app.developerName
    }


    private var essentialsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: "App Essentials", subtitle: "The apps nearly everyone has") {
                CategoryAppsView(title: "App Essentials", apps: feed.essentials)
            }
            rail(Array(feed.essentials.prefix(15)))
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: "Recently Updated", subtitle: "Fresh builds from your sources") {
                CategoryAppsView(title: "Recently Updated",
                                 apps: Array(feed.all.prefix(200)))
            }
            rail(feed.recent)
        }
    }

    private var popularSection: some View {
        let ranked = feed.popular
        return VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: "Popular Apps", subtitle: "Charting on the App Store right now") {
                CategoryAppsView(title: "Popular Apps", apps: ranked.map(\.app))
            }
            rail(Array(ranked.prefix(15).map(\.app)))
        }
    }

    private var healthSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: "Essential Health & Fitness Apps", subtitle: "Move more, sleep better") {
                CategoryAppsView(title: "Health & Fitness", apps: feed.healthFitness)
            }
            rail(Array(feed.healthFitness.prefix(15)))
        }
    }

    private var socialSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: "Essential Social Apps", subtitle: "Stay in touch") {
                CategoryAppsView(title: "Social", apps: feed.social)
            }
            rail(Array(feed.social.prefix(15)))
        }
    }

    private func unlockedSection(_ bucket: UnlockBucket) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(title: bucket.unlock.title, subtitle: bucket.unlock.subtitle) {
                CategoryAppsView(title: bucket.unlock.title, apps: bucket.apps)
            }
            rail(Array(bucket.apps.prefix(15)))
        }
    }

    /// The App Store's category chips under the title: one capsule per
    /// category, a symbol and a name, scrolling sideways.
    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // In the order set under Settings > Discover Categories, with
                // the ones switched off there left out. "Other" is what an app
                // falls into when nothing placed it, so it is never a chip.
                ForEach(preferences.chipCategories(feed.categories,
                                                   name: \.name,
                                                   count: { $0.count })) { bucket in
                    NavigationLink {
                        CategoryAppsView(title: bucket.name, apps: bucket.apps)
                    } label: {
                        HStack(spacing: 6) {
                            CategoryIcon(category: bucket.name, size: 18)
                            Text(bucket.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        // At least 38, and taller when the text is: a fixed
                        // height left accessibility-size names spilling out
                        // of the capsule.
                        .padding(.vertical, 6)
                        .frame(minHeight: 38)
                        .background(Capsule().fill(Color(.secondarySystemFill)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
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
        PagedRail(items: apps,
                  peek: 0,
                  columnSpacing: AppStoreMetrics.railGap,
                  rowSpacing: 0,
                  rowHeight: AppStoreMetrics.lockupRowPitch,
                  separatorInset: AppStoreMetrics.lockupIcon + AppStoreMetrics.lockupIconGap) { item in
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

    /// Re-runs the search for the current query without blocking the main
    /// actor. A newer keystroke cancels the older pass, and a short delay
    /// lets a burst of typing collapse into one aggregate.
    private func runSearch(debounce: Bool = true) {
        searchTask?.cancel()
        let query = trimmedQuery
        guard !query.isEmpty else {
            searchResultList = nil
            return
        }
        // Snapshotted here, on the main actor, and handed to a pure function.
        let apps = sources.apps
        searchTask = Task { @MainActor in
            if debounce {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            let found = await Task.detached(priority: .userInitiated) {
                SourceStore.aggregate(apps, searchText: query)
            }.value
            guard !Task.isCancelled else { return }
            searchResultList = found
        }
    }

    private var searchResults: some View {
        let found = searchResultList ?? []
        let results = searchFilter.map {
            $0.apply(to: found, context: filterContext(for: categories))
        } ?? found
        return Group {
            if searchResultList == nil {
                Color.clear
            } else if found.isEmpty {
                VStack(spacing: 0) {
                    EmptyStateView(icon: "magnifyingglass",
                                   title: "No matches",
                                   message: "Nothing matches \"\(trimmedQuery)\".")
                }
            } else {
                List {
                    FilterBar(count: results.count, selection: $searchFilter)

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
            // iOS 26 has no bar above the page: the title row is the page's
            // own, and without it the empty page had no title and no
            // Repositories button.
            if #available(iOS 26.0, *) {
                DiscoverTitleRow(title: "Discover", trailing: repositoriesButton)
            }
            emptyStateBody
            Spacer(minLength: 0)
        }
    }

    private var emptyStateBody: some View {
        EmptyStateView(icon: CompatibleSymbol.name("text.rectangle.page"),
                       title: "Nothing to Discover Yet",
                       message: "The apps here come from repositories you add.") {
            Button("Add a Repository") { addingRepository = true }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $addingRepository) { AddSourceSheet() }
    }

    /// What the page shows for the second or so before its first feed is
    /// built: the title row where it will be, and nothing under it to jump.
    @ViewBuilder private var loadingFeed: some View {
        if #available(iOS 26.0, *) {
            VStack(spacing: 0) {
                DiscoverTitleRow(title: "Discover", trailing: repositoriesButton)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            Color.clear
        }
    }

    // MARK: Building

    /// Shows the feed saved at the end of the last launch while this one's is
    /// built, so the page opens full instead of blank for a second or two.
    private func warmFirstScreen(of saved: DiscoverFeedSnapshot) async {
        let firstScreen = saved.hero.prefix(2) + saved.essentials.prefix(3)
            + saved.recent.prefix(3) + saved.unlocked.prefix(1).flatMap { $0.apps.prefix(3) }
        let icons = Array(Set(firstScreen.compactMap { categories.iconURL(for: $0.app) }))
        let heroIcons = saved.hero.prefix(2).compactMap { categories.iconURL(for: $0.app) }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskGroup(of: Void.self) { loads in
                    for url in icons { loads.addTask { _ = await ImageCache.shared.image(for: url) } }
                    for url in heroIcons {
                        loads.addTask {
                            _ = await IconPalette.shared.color(for: url)
                            _ = await IconPalette.shared.meshColors(for: url)
                        }
                    }
                }
            }
            group.addTask { try? await Task.sleep(nanoseconds: 400_000_000) }
            // Whichever finishes first.
            await group.next()
            group.cancelAll()
        }
    }

    static func preloadSavedFeed() {
        DiscoverFeedSnapshot.preload()
    }

    private func restoreSavedFeed() {
        Task { @MainActor in
            guard let saved = await DiscoverFeedSnapshot.loaded(),
                  feedOrigin == .none else { return }
            // The icons on the first screen, into memory before the feed is
            // shown, so it opens with its artwork rather than placeholders
            // that fill in a moment later. Bounded: a slow disk shows the feed
            // anyway.
            await warmFirstScreen(of: saved)
            guard feedOrigin == .none else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                saved.apply(to: &feed)
                feedOrigin = .saved
            }
        }
    }

    /// The slices that only move when the catalogue itself does: deduping
    /// every repository's apps and re-sorting the result is the expensive
    /// half, and background metadata resolution cannot change its outcome.
    private func rebuildCatalog() {
        hasBuilt = true

        // Snapshotted on the main actor, built off it. See
        // `DiscoverFeedBuilder.catalogue`.
        // Nothing to build from until the store has read its listings once;
        // building now would publish an empty feed and flash it.
        guard sources.hasLoadedApps else { return }

        let apps = sources.apps
        let featuredIDs = sources.sources.map(\.featuredAppIDs)

        catalogueRebuild?.cancel()
        catalogueRebuild = Task { @MainActor in
            // The metadata cache is read off the main thread at launch; a feed
            // built before it lands would publish without ratings or genres
            // and then reshuffle when they arrive.
            await categories.cacheLoaded()
            guard !Task.isCancelled else { return }
            let resolved = categories.resolved
            let chartPositions = categories.chartPositions
            // The catalogue and the slices derived from it are built together
            // and published in one go. Publishing the catalogue first drew the
            // shelves, and the chips and featured card landed a beat later
            // above them, pushing the whole page down.
            let (catalogue, slices) = await Task.detached(priority: .userInitiated) {
                let catalogue = DiscoverFeedBuilder.catalogue(apps: apps, featuredIDs: featuredIDs)
                let slices = DiscoverFeedBuilder.build(
                    DiscoverFeedInputs(all: catalogue.all,
                                       featured: catalogue.featured,
                                       resolved: resolved,
                                       chartPositions: chartPositions))
                return (catalogue, slices)
            }.value

            guard !Task.isCancelled else { return }

            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                feed.all = catalogue.all
                feed.featured = catalogue.featured
                feed.recent = catalogue.recent
                feed.unlocked = catalogue.unlocked
                apply(slices)
                feedOrigin = .live
            }
            DiscoverFeedSnapshot.save(feed: feed)

            // Anything that resolved while this was building.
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
    private func apply(_ slices: DiscoverFeedSlices) {
        feed.hero = slices.hero
        feed.popular = slices.popular
        feed.essentials = slices.essentials
        feed.healthFitness = slices.healthFitness
        feed.social = slices.social
        feed.categories = slices.categories
    }

    private func rebuildDerived() {
        // Nothing to derive from until this launch's own feed exists. A saved
        // feed holds only a slice of the catalogue, and slices derived from
        // that would be wrong.
        guard feedOrigin == .live else { return }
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

            apply(slices)

            isRebuildingDerived = false
            if derivedRebuildIsPending {
                derivedRebuildIsPending = false
                rebuildDerived()
            }
        }
    }
}

/// Search inside Discover itself, below iOS 26. From iOS 26 the App Store's
/// arrangement applies instead - a Search tab, see `DiscoverSearchView` - and a
/// second field here would sit underneath the tab bar.
private struct InTabSearch: ViewModifier {
    @Binding var text: String

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.systemSearch(text: $text)
        }
    }
}


// MARK: - Title bar

/// The App Store's top of page: on iOS 26 and later the title and the button
/// share one 54pt row, which is not something the system large title does -
/// its buttons sit in the bar above the title. So the bar is hidden and the
/// row is the first thing in the scroll view. Earlier systems keep the
/// system large title.
private struct DiscoverTitleBar<Trailing: View>: ViewModifier {

    let title: String
    let trailing: Trailing

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // The App Store shows no bar at all on its front pages: the row
            // scrolls away and content runs up under the status bar. The
            // title is still set so pushed pages get "Discover" as their
            // back button.
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { trailing } }
        }
    }
}

/// Title at the left, the account-style button at the right, 20pt margins.
private struct DiscoverTitleRow<Trailing: View>: View {

    let title: String
    let trailing: Trailing

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            circleButton
        }
        .padding(.horizontal, AppStoreMetrics.margin)
        .frame(minHeight: 52)
    }

    /// The button sits in content rather than in a toolbar, so it does not
    /// get the bar's glass for free: on iOS 26 it gets its own interactive
    /// glass circle, like the bar buttons beside it in other apps.
    @ViewBuilder private var circleButton: some View {
        if #available(iOS 26, *) {
            trailing
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        } else {
            trailing
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color(.tertiarySystemFill)))
        }
    }
}

// MARK: - Saved feed

/// The Discover feed as it last stood, kept on disk between launches.
///
/// Building the feed means reading every listing of every repository and
/// sorting them - over a second on a phone with a large repository - and the
/// page was blank for all of it on every launch. This is what was on screen
/// last time, shown until the fresh build replaces it. Lists are trimmed to
/// what the page itself draws; the full catalogue arrives with the build.
struct DiscoverFeedSnapshot: Codable {

    /// Bumped whenever the shape changes, so an old file is ignored rather
    /// than decoded wrongly.
    static let version = 1

    struct Ranked: Codable {
        let app: BrowseApp
        let position: Int
    }

    var version = Self.version
    var all: [BrowseApp]
    var featured: [BrowseApp]
    var recent: [BrowseApp]
    var hero: [BrowseApp]
    var essentials: [BrowseApp]
    var popular: [Ranked]
    var healthFitness: [BrowseApp]
    var social: [BrowseApp]
    var unlocked: [DiscoverTab.UnlockBucket]
    var categories: [DiscoverTab.CategoryBucket]

    /// Enough for every rail, which draws fifteen. Anything longer - a
    /// "See All" list, a category's full page - waits for the build, which is
    /// a second or two behind. Saving more made this file slower to read
    /// than the build it stands in for.
    private static let railLimit = 15
    /// A category's chip needs only its name and count; a few apps keep its
    /// page from opening empty in the moment before the build lands.
    private static let categoryLimit = 6

    private static var file: URL {
        Paths.caches.appendingPathComponent("DiscoverFeed.json")
    }

    static func save(feed: DiscoverTab.FeedValue) {
        let snapshot = DiscoverFeedSnapshot(
            all: Array(feed.all.prefix(railLimit)),
            featured: Array(feed.featured.prefix(railLimit)),
            recent: feed.recent,
            hero: feed.hero,
            essentials: Array(feed.essentials.prefix(railLimit)),
            popular: feed.popular.prefix(railLimit).map { Ranked(app: $0.app, position: $0.position) },
            healthFitness: Array(feed.healthFitness.prefix(railLimit)),
            social: Array(feed.social.prefix(railLimit)),
            unlocked: feed.unlocked.map {
                DiscoverTab.UnlockBucket(unlock: $0.unlock, apps: Array($0.apps.prefix(railLimit)))
            },
            categories: feed.categories.map {
                DiscoverTab.CategoryBucket(name: $0.name, apps: Array($0.apps.prefix(categoryLimit)),
                                           count: $0.count)
            })
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    /// The read started by `preload`, so the launch reads the file once.
    @MainActor private static var pending: Task<DiscoverFeedSnapshot?, Never>?

    @MainActor static func preload() {
        guard pending == nil else { return }
        pending = Task.detached(priority: .userInitiated) { load() }
    }

    /// The saved feed, read once per launch and then let go: it is only for
    /// the first second or two.
    @MainActor static func loaded() async -> DiscoverFeedSnapshot? {
        preload()
        let result = await pending?.value
        return result
    }

    static func load() -> DiscoverFeedSnapshot? {
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(DiscoverFeedSnapshot.self, from: data),
              snapshot.version == version else { return nil }
        return snapshot
    }

    func apply(to feed: inout DiscoverTab.FeedValue) {
        feed.all = all
        feed.featured = featured
        feed.recent = recent
        feed.hero = hero
        feed.essentials = essentials
        feed.popular = popular.map { (app: $0.app, position: $0.position) }
        feed.healthFitness = healthFitness
        feed.social = social
        feed.unlocked = unlocked
        feed.categories = categories
    }
}
