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
import UIKit

struct DiscoverTab: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var categories: AppCategoryStore

    @State private var searchText = ""
    @State private var feed = Feed()
    @State private var hasBuilt = false
    @State private var showingRepositories = false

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
            // rows ran straight under the clock. This gives scrolled content
            // the same blur to pass under that a real navigation bar would
            // have.
            .overlay(alignment: .top) { StatusBarBlur() }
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
                }
                .buttonStyle(.plain)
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
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                // A capsule of equal width and height is a circle, and it is
                // the shape the system's own glass controls take - the
                // rounded-rectangle path reads as a squircle at this size.
                .glassPill(interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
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
                if feed.hero.count >= 3 { featuredSection }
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

    /// What leads the feed.
    ///
    /// Repositories can nominate featured apps, and when one does that is the
    /// most editorial signal available. Most publish an empty list, so the
    /// fallback is the highest-rated apps Apple actually has ratings for -
    /// still real data, just measured rather than chosen.
    private func makeHero(from all: [BrowseApp], featured: [BrowseApp]) -> [BrowseApp] {
        // A repo nominating one or two apps used to be enough to pre-empt the
        // rated fallback below, and then the section vanished outright at the
        // call site's own `count >= 3` gate - a small repo's featuredApps
        // silently blanked a section that otherwise had ten good candidates.
        if featured.count >= 3 { return featured }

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

        return Array(rated)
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

/// The blurred band behind the status bar.
///
/// Discover hides the navigation bar - see `navigationBarHidden` on the body -
/// so nothing draws the band that a real bar would, and scrolled rows ran
/// straight under the clock.
///
/// The height is measured rather than written down: the status bar is 59pt on
/// a Dynamic Island phone, 47 on a notched one and 20 on a home-button one,
/// and it is the window that knows which of those this is. A zero height -
/// which is what this was - is not a thin band, it is no band at all.
private struct StatusBarBlur: View {

    @State private var height: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .frame(height: height)
            // Lets the band extend up out of the safe area it is measuring;
            // without this it would sit below the status bar rather than
            // behind it.
            .ignoresSafeArea(edges: .top)
            .onAppear { height = Self.statusBarHeight }
    }

    private static var statusBarHeight: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets.top ?? 0
    }
}
