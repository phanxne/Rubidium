//
//  DiscoverFeedBuilder.swift
//  Rubidium
//
//  The Discover feed's derived slices, computed away from the main thread.
//
//  These used to be built inline in the view. Measured on a 15,000-listing
//  catalogue that cost 900-1200ms of blocked main thread, and it ran again
//  every time a batch of App Store metadata landed - which, while lookups are
//  streaming in, is every few seconds. It read as the carousel freezing for
//  about a second after a swipe, because a release is when the eye is on
//  motion, but nothing about it was the gesture: the same stall happens with
//  no finger on the screen at all.
//
//  Everything here is a pure function of its inputs, which is what lets it run
//  off the main actor at all. `AppCategoryStore`'s two dictionaries are
//  snapshotted by the caller and passed in rather than queried - a store read
//  from a background task would be exactly the main-actor hop this exists to
//  avoid.
//

import Foundation

/// A snapshot of everything the derived slices are computed from.
struct DiscoverFeedInputs: Sendable {
    let all: [BrowseApp]
    let featured: [BrowseApp]
    /// Canonical bundle identifiers that have at least one modified build in
    /// any repository. See `DiscoverCatalogue.tweakedIDs`.
    let tweakedIDs: Set<String>
    /// `AppCategoryStore.resolved` at the moment the rebuild was requested.
    let resolved: [String: AppStoreMetadata]
    /// `AppCategoryStore.chartPositions`, likewise.
    let chartPositions: [Int: [String: Int]]
}

/// What one rebuild produces.
struct DiscoverFeedSlices: Sendable {
    var hero: [BrowseApp] = []
    var popular: [(app: BrowseApp, position: Int)] = []
    var essentials: [BrowseApp] = []
    var healthFitness: [BrowseApp] = []
    var social: [BrowseApp] = []
    var categories: [DiscoverTab.CategoryBucket] = []
}

/// The catalogue-wide slices, which change only when a repository does.
struct DiscoverCatalogue: Sendable {
    var all: [BrowseApp] = []
    var featured: [BrowseApp] = []
    var recent: [BrowseApp] = []
    var unlocked: [DiscoverTab.UnlockBucket] = []
    /// Apps that have a tweaked build, by canonical bundle identifier.
    ///
    /// Read off every listing, not the one that won the dedupe: a modified
    /// build usually shares its bundle identifier with the stock app, so the
    /// listing the catalogue keeps for it can be any of them.
    var tweakedIDs: Set<String> = []
}

enum DiscoverFeedBuilder {

    /// Dedupe, sort and bucket the whole catalogue.
    ///
    /// Measured at ~3s of blocked main thread on a 15,000-listing repository,
    /// which is what made the Discover tab slow to open. Pure, so it runs off
    /// the main actor like the derived slices below it.
    static func catalogue(apps: [BrowseApp], featuredIDs: [[String]]) -> DiscoverCatalogue {
        var catalogue = DiscoverCatalogue()
        catalogue.all = SourceStore.aggregate(apps)
        catalogue.featured = SourceStore.featured(from: catalogue.all, featuredIDs: featuredIDs)
        catalogue.recent = Array(catalogue.all.prefix(9))
        catalogue.unlocked = unlockBuckets(from: catalogue.all)
        catalogue.tweakedIDs = Set(apps.lazy
            .filter { ModUnlock.isModified($0.app) }
            .map { SourceStore.canonicalIdentifier($0.app.bundleIdentifier) })
        return catalogue
    }

    /// Rails for what a modified build unlocks - the one axis here with no App
    /// Store equivalent. Only tiers with enough builds to fill a rail appear.
    private static func unlockBuckets(from all: [BrowseApp]) -> [DiscoverTab.UnlockBucket] {
        var buckets: [ModUnlock: [BrowseApp]] = [:]
        for app in all {
            guard let unlock = ModUnlock.detect(in: app.app) else { continue }
            buckets[unlock, default: []].append(app)
        }
        return buckets
            .filter { $0.value.count >= 9 }
            .sorted { $0.value.count > $1.value.count }
            .prefix(3)
            .map { DiscoverTab.UnlockBucket(unlock: $0.key, apps: $0.value) }
    }

    static func build(_ inputs: DiscoverFeedInputs) -> DiscoverFeedSlices {
        var slices = DiscoverFeedSlices()
        slices.hero = hero(inputs)
        slices.popular = charts(inputs)
        slices.essentials = mostRated(inputs)
        slices.healthFitness = mostRated(inputs, inGenre: "Health & Fitness")
        slices.social = mostRated(inputs, inGenre: "Social Networking")
        slices.categories = categories(inputs)
        return slices
    }

    /// What the repositories themselves nominate, however few that is.
    ///
    /// A repo's `featuredApps` is the one editorial signal the format has -
    /// somebody chose those, for this repo, on purpose - so one nominated app
    /// beats ten apps sorted by an App Store rating that says nothing about
    /// the build being offered. Requiring three of them meant a repo that
    /// nominated two got a rating chart instead of its own picks.
    ///
    /// The rating fallback stays for repos that nominate nothing at all,
    /// which is most of them.
    private static func hero(_ inputs: DiscoverFeedInputs) -> [BrowseApp] {
        if !inputs.featured.isEmpty { return inputs.featured }

        return Array(inputs.all.compactMap { app -> (BrowseApp, Double)? in
            guard let metadata = inputs.resolved[app.app.bundleIdentifier],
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
        .map(\.0))
    }

    /// Only apps that genuinely place in Apple's public top-free chart for
    /// their genre. Most of a sideload repo does not chart at all, and an
    /// invented rank would be worse than an absent section.
    private static func charts(_ inputs: DiscoverFeedInputs) -> [(app: BrowseApp, position: Int)] {
        inputs.all
            .compactMap { app -> (app: BrowseApp, position: Int)? in
                guard let genreId = inputs.resolved[app.app.bundleIdentifier]?.primaryGenreId,
                      let position = inputs.chartPositions[genreId]?[app.app.bundleIdentifier]
                else { return nil }
                return (app: app, position: position)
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
    private static func mostRated(_ inputs: DiscoverFeedInputs,
                                  inGenre genre: String? = nil) -> [BrowseApp] {
        inputs.all.compactMap { app -> (BrowseApp, Int)? in
            guard let metadata = inputs.resolved[app.app.bundleIdentifier],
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

    private static func categories(_ inputs: DiscoverFeedInputs) -> [DiscoverTab.CategoryBucket] {
        var buckets: [String: [BrowseApp]] = [:]
        for app in inputs.all {
            // The store's own `category(for:)`, inlined: the real App Store
            // genre where it is known, the instant keyword guess otherwise.
            let name = inputs.resolved[app.app.bundleIdentifier]?.primaryGenreName
                ?? AppCategorizer.guess(app.app)
            buckets[name, default: []].append(app)
        }
        var result = buckets.keys.sorted { lhs, rhs in
            // "Other" is where everything unrecognised lands, so it is the
            // least useful tile and belongs last regardless of alphabet.
            if lhs == AppCategorizer.fallback { return false }
            if rhs == AppCategorizer.fallback { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }.map { DiscoverTab.CategoryBucket(name: $0, apps: buckets[$0] ?? []) }

        let tweaked = tweakedApps(inputs)
        if !tweaked.isEmpty {
            result.append(DiscoverTab.CategoryBucket(name: AppCategorizer.tweakedChip, apps: tweaked))
        }
        return result
    }

    /// Apps that have a tweaked build, with the well-known ones first.
    ///
    /// A tweaked app is nearly always an app the App Store already has: the
    /// build is the stock app's bundle identifier with something changed. So
    /// this is the stock apps that have tweaks, led by how many people rate
    /// them - the ones someone is looking for - and not the builds that
    /// changed their identifier to something the App Store has never heard of,
    /// which are few, mostly old, and the least trustworthy of the lot.
    ///
    /// When App Store data is off, or has not arrived yet, there is nothing to
    /// tell the two apart, so every app with a tweaked build is listed.
    private static func tweakedApps(_ inputs: DiscoverFeedInputs) -> [BrowseApp] {
        let known = !inputs.resolved.isEmpty
        return inputs.all
            .filter { app in
                let id = SourceStore.canonicalIdentifier(app.app.bundleIdentifier)
                guard inputs.tweakedIDs.contains(id) else { return false }
                return !known || inputs.resolved[app.app.bundleIdentifier] != nil
            }
            .sorted {
                let a = inputs.resolved[$0.app.bundleIdentifier]?.userRatingCount ?? 0
                let b = inputs.resolved[$1.app.bundleIdentifier]?.userRatingCount ?? 0
                return a != b ? a > b
                    : $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
            }
    }
}
