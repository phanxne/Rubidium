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
    @State private var feed = Feed()
    @State private var hasBuilt = false
    @State private var showingRepositories = false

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

                Group {
                    if sources.sources.isEmpty {
                        emptyState
                    } else if !trimmedQuery.isEmpty {
                        searchResults
                    } else if feed.all.count < Self.smallCatalogue {
                        smallCatalogueList
                    } else if #available(iOS 26.0, *) {
                        // Under the bar, so the title row sits where the App Store's
                        // does - the bar is transparent over it until the page moves.
                        content
                            .ignoresSafeArea(.container, edges: .top)
                            // No blur over the title while it is still on the page; the
                            // bar gets its edge back once the title has gone under it.
                            .scrollEdgeEffectHidden(!titleIsUnderBar, for: .top)
                            // The App Store's soft fade, not a hard-edged band.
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
                                       collapsed: titleIsUnderBar,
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
        .onChange(of: sources.revision) { _ in rebuildCatalog() }
        .onChange(of: trimmedQuery) { _ in runSearch() }
        .onAppear {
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
            Image(systemName: "globe.desk")
        }
        .accessibilityLabel("Repositories")
    }

    // MARK: Feed

    /// True once the large title row has scrolled up under the bar, which is
    /// when the bar's own small title fades in.
    @State private var titleIsUnderBar = false

    /// Height of the status bar, which the scroll view now runs under.
    private static var statusBarInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets.top ?? 48
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
            if #available(iOS 26.0, *) {
                // The App Store's own title row: the title and the account-style
                // button on one line, scrolling away with the page. The bar above
                // it is the plain inline one.
                DiscoverTitleRow(title: "Discover", trailing: repositoriesButton)
                    .padding(.top, Self.statusBarInset)
                    .background(GeometryReader { proxy in
                        let bottom = proxy.frame(in: .global).maxY
                        Color.clear
                            .onAppear { titleIsUnderBar = bottom < 70 }
                            .onChange(of: bottom) { titleIsUnderBar = $0 < 70 }
                    })
            }
            // Every threshold is "enough to fill the shape this section draws"
            // rather than "more than nothing": a three-row paged rail holding
            // two apps, or a two-row category strip holding one tile, reads as
            // a rendering bug on a small repository.
            LazyVStack(alignment: .leading, spacing: AppStoreMetrics.shelfGap - AppStoreMetrics.lockupRowInset) {
                // One card is a whole section here, unlike the three-row
                // rails below - so this gates on "any" rather than "enough".
                if !preferences.chipCategories(feed.categories, name: \.name, count: { $0.apps.count }).isEmpty {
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
                                                   count: { $0.apps.count })) { bucket in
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
                        .frame(height: 38)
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
/// its buttons sit in the bar above the title. So the bar is the plain inline
/// one, the row is the first thing in the scroll view, and the bar shows its
/// own small title once the row has gone under it. Earlier systems keep the
/// system large title.
private struct DiscoverTitleBar<Trailing: View>: ViewModifier {

    let title: String
    let collapsed: Bool
    let trailing: Trailing

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .font(.headline)
                            .opacity(collapsed ? 1 : 0)
                            .animation(.easeInOut(duration: 0.15), value: collapsed)
                            .accessibilityHidden(true)
                    }
                }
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
