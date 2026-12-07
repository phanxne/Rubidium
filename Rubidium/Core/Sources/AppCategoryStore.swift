//
//  AppCategoryStore.swift
//  Rubidium
//
//  App Store data surface: every app gets an instant category guess from
//  AppCategorizer's keywords, while AppCategoryLookup quietly resolves real
//  Apple metadata - rating, real developer, description, screenshots, age
//  rating - in the background and upgrades the cache when it lands. Resolved
//  bundle IDs persist to disk so a 15,000-app repo isn't re-earned through
//  the ~20/min iTunes ceiling on every launch.
//

import Combine
import Foundation

@MainActor
final class AppCategoryStore: ObservableObject {

    /// bundleIdentifier -> resolved App Store metadata. Only real iTunes hits
    /// land here; the keyword category guess is computed on demand and never
    /// persisted, since it's free and its accuracy is expected to improve as
    /// the keyword table improves.
    ///
    /// Deliberately NOT `@Published`. A browse screen queues 200 lookups, and
    /// publishing each resolution separately re-ran every observing view's
    /// body once per lookup - which for the Discover feed meant re-deriving
    /// the hero ranking and the chart list over the whole 15,000-app
    /// catalogue, twice each, two hundred times, on the main actor while the
    /// user was scrolling. Nothing on screen needs to see resolutions
    /// individually: they land seconds apart and touch a handful of rows.
    /// `revision` announces them in batches instead.
    private var resolvedStorage: [String: AppStoreMetadata] = [:]

    /// Whether Apple's public endpoints are consulted at all - see
    /// `Preferences.disablesAppStoreInfo`.
    ///
    /// Switching this off stops every fetch *and* hides what is already
    /// cached, rather than only one or the other. Leaving the cache readable
    /// would mean the app someone looked at last week still showed a rating
    /// while a new one did not, which reads as a bug rather than a setting.
    /// Nothing is deleted, so switching it back on is instant.
    var usesAppStoreInfo = true {
        didSet {
            guard usesAppStoreInfo != oldValue else { return }
            revision &+= 1
        }
    }

    /// What everything outside this file reads. Empty while App Store info
    /// is off, which is what makes one switch cover every screen.
    var resolved: [String: AppStoreMetadata] {
        usesAppStoreInfo ? resolvedStorage : [:]
    }

    /// Ticks after a batch of resolutions lands, at most once per coalescing
    /// window. Observers redraw off this rather than off each resolution.
    @Published private(set) var revision = 0

    private let lookup: AppCategoryLookup
    private let cacheFile: URL
    /// genreId -> (bundleIdentifier -> 1-based chart position). One fetch
    /// covers every app in that genre, so this is keyed by genre rather than
    /// by app. In-memory: charts move daily and are cheap to re-fetch.
    private var chartStorage: [Int: [String: Int]] = [:]

    var chartPositions: [Int: [String: Int]] {
        usesAppStoreInfo ? chartStorage : [:]
    }

    private var inFlight: Set<String> = []
    private var permanentMisses: Set<String> = []
    private var chartsInFlight: Set<Int> = []
    private var isCoalescing = false
    private var cacheIsDirty = false

    init(lookup: AppCategoryLookup = .shared,
         cacheFile: URL = Paths.appCategories.appendingPathComponent("metadata.json")) {
        self.lookup = lookup
        self.cacheFile = cacheFile
        // Off the main thread. This ran inline, and decoding a few thousand
        // entries held the first frame for over 100ms in Release and seconds
        // in Debug - long enough that taps in the first moments after launch
        // went nowhere.
        cacheLoad = Task { [cacheFile] in
            let cached = await Task.detached(priority: .userInitiated) {
                Self.readCache(cacheFile)
            }.value
            // Anything resolved while the file was being read is newer.
            resolvedStorage = cached.merging(resolvedStorage) { _, newer in newer }
            isCacheLoaded = true
            revision &+= 1
            let deferred = deferredUntilLoaded
            deferredUntilLoaded = []
            for work in deferred { work() }
        }
    }

    private var cacheLoad: Task<Void, Never>?
    private var isCacheLoaded = false
    /// Lookups asked for before the cache was read. Run once it is, so an app
    /// already in the cache is not fetched again just because the request
    /// arrived first.
    private var deferredUntilLoaded: [() -> Void] = []

    /// Returns once the cached metadata is in `resolved`. Whatever snapshots
    /// `resolved` to build something that will not rebuild on `revision`
    /// should wait for this.
    func cacheLoaded() async {
        await cacheLoad?.value
    }

    /// True, after deferring `work`, while the cache is still being read.
    private func deferWhileLoading(_ work: @escaping () -> Void) -> Bool {
        guard !isCacheLoaded else { return false }
        deferredUntilLoaded.append(work)
        return true
    }

    /// Best category available right now: the real App Store genre if
    /// resolved, otherwise the instant keyword guess.
    func category(for app: AltApp) -> String {
        resolved[app.bundleIdentifier]?.primaryGenreName ?? AppCategorizer.guess(app)
    }

    func metadata(for bundleIdentifier: String) -> AppStoreMetadata? {
        resolved[bundleIdentifier]
    }

    /// What to call this app on a browsing screen: its real App Store name if
    /// Apple knows it, otherwise whatever the repository called it.
    ///
    /// Only for browsing. Screens where one mod has to be told apart from
    /// another - the variant picker, a repository's own listing - must keep
    /// the repo's name, since that is the only thing distinguishing two builds
    /// that share a bundle identifier.
    func displayName(for app: AltApp) -> String {
        guard let trackName = resolved[app.bundleIdentifier]?.trackName,
              !trackName.isEmpty else { return app.name }
        return trackName
    }

    /// The app's real App Store artwork where Apple knows it, otherwise
    /// whatever icon the repository listing carries.
    ///
    /// Unlike `displayName`, this has no exception for a mod-distinguishing
    /// screen: the icon carries no identity information the way a name does
    /// - "Other builds" and the variant picker still show each mod's own
    /// listing *name* to tell them apart, but there is nothing wrong with all
    /// of them using the same, higher-resolution App Store artwork for the
    /// same underlying app.
    func iconURL(for app: AltApp) -> URL? {
        resolved[app.bundleIdentifier]?.artworkURL512 ?? app.iconURL
    }

    /// Queues background iTunes lookups for any of these apps not already
    /// resolved, in-flight, or a known permanent miss. Safe to call
    /// repeatedly (e.g. on every `onAppear`) - already-queued work is
    /// skipped, not duplicated.
    /// - Parameter limit: how many identifiers to take this call. The default
    ///   is deliberately far larger than the old per-request one: these go out
    ///   batched, so the cost is `limit / 100` requests rather than `limit`.
    func ensureResolving(_ apps: [BrowseApp], limit: Int = 2_000) {
        guard usesAppStoreInfo else { return }
        if deferWhileLoading({ [weak self] in self?.ensureResolving(apps, limit: limit) }) { return }
        // Deduped before the limit is applied, not after. One bundle
        // identifier routinely carries hundreds of separate mod listings
        // (356 for Instagram alone), so taking the first N *listings* spent
        // most of the budget asking about the same handful of apps over and
        // over.
        var seen = Set<String>()
        var candidates: [String] = []
        for app in apps {
            let identifier = app.app.bundleIdentifier
            guard resolvedStorage[identifier] == nil,
                  permanentMisses.contains(identifier) == false,
                  inFlight.contains(identifier) == false,
                  seen.insert(identifier).inserted else { continue }
            candidates.append(identifier)
            if candidates.count >= limit { break }
        }

        guard !candidates.isEmpty else { return }
        resolve(candidates)
    }

    /// Resolves a batch in as few requests as the endpoint allows.
    ///
    /// One request per identifier is what kept catalogue-wide coverage near
    /// 4%: at the lookup's rate limit a 3,500-identifier catalogue needs about
    /// thirteen hours that way, so every screen keyed to App Store data was
    /// drawing from whatever fraction had trickled in. Batched it is under a
    /// minute.
    private func resolve(_ identifiers: [String]) {
        for identifier in identifiers { inFlight.insert(identifier) }

        Task {
            defer { for identifier in identifiers { inFlight.remove(identifier) } }

            // Each chunk is recorded as it arrives, so a failure part-way
            // through a large catalogue keeps what the earlier chunks found
            // instead of throwing the whole batch away.
            let found = try? await lookup.metadata(
                forBundleIdentifiers: identifiers,
                onChunk: { [weak self] chunk, results in
                    guard let self else { return }
                    for (identifier, metadata) in results {
                        self.resolvedStorage[identifier] = metadata
                    }
                    // Absent from a chunk's response means Apple has no listing
                    // under that identifier. That is an answer, and it will not
                    // change. Identifiers in chunks that never ran are not
                    // recorded, so the next screen that needs them tries again.
                    for identifier in chunk where results[identifier] == nil {
                        self.permanentMisses.insert(identifier)
                    }
                    self.noteChanged()
                })

            // A 403, a timeout, or no network says nothing about whether the
            // remaining apps exist - see `resolveOne`.
            guard let found else { return }

            for identifier in found.keys {
                ensureResolvingChart(bundleIdentifier: identifier)
            }
        }
    }

    /// Convenience for a single-app screen (AppDetailView) - same
    /// dedup/in-flight guarantees as the batch form.
    func ensureResolving(bundleIdentifier: String) {
        if deferWhileLoading({ [weak self] in self?.ensureResolving(bundleIdentifier: bundleIdentifier) }) {
            return
        }
        guard usesAppStoreInfo,
              resolvedStorage[bundleIdentifier] == nil,
              permanentMisses.contains(bundleIdentifier) == false,
              inFlight.contains(bundleIdentifier) == false else { return }
        inFlight.insert(bundleIdentifier)
        Task {
            await resolveOne(bundleIdentifier)
        }
    }

    /// This app's position in its genre's top-free chart, if it places at all.
    /// nil for the overwhelming majority of repo apps, which is the honest
    /// answer - the App Store shows no chart line for an unranked app either.
    func chartPosition(for bundleIdentifier: String) -> Int? {
        guard let genreId = resolved[bundleIdentifier]?.primaryGenreId else { return nil }
        return chartStorage[genreId]?[bundleIdentifier]
    }

    /// Fetches the charts for the genres these apps actually occupy, busiest
    /// genre first.
    ///
    /// `ensureResolvingChart(bundleIdentifier:)` only ever fires as a side
    /// effect of a *fresh* lookup, so a launch that reads its metadata back
    /// from disk resolves nothing and therefore fetches no charts at all -
    /// leaving every chart position nil no matter how much metadata is
    /// cached. A browse screen calls this to seed the charts its apps need.
    ///
    /// Bounded because each genre is one rate-limited request: the busiest
    /// handful of genres covers nearly every app on screen, and the tail
    /// would just spend the budget for a chart nobody scrolls to.
    func ensureResolvingCharts(for apps: [BrowseApp], genreLimit: Int = 8) {
        guard usesAppStoreInfo else { return }
        if deferWhileLoading({ [weak self] in self?.ensureResolvingCharts(for: apps, genreLimit: genreLimit) }) {
            return
        }
        var appsPerGenre: [Int: Int] = [:]
        for app in apps {
            guard let genreId = resolvedStorage[app.app.bundleIdentifier]?.primaryGenreId else { continue }
            appsPerGenre[genreId, default: 0] += 1
        }

        let busiest = appsPerGenre
            .sorted { $0.value > $1.value }
            .prefix(genreLimit)
            .map(\.key)

        for genreId in busiest {
            ensureResolvingChart(genreId: genreId)
        }
    }

    /// Fetches the genre chart this app would appear in, once its metadata
    /// (and therefore its genre) is known. One fetch serves every app in that
    /// genre, so repeat calls across a browse session are nearly free.
    func ensureResolvingChart(bundleIdentifier: String) {
        if deferWhileLoading({ [weak self] in self?.ensureResolvingChart(bundleIdentifier: bundleIdentifier) }) {
            return
        }
        guard usesAppStoreInfo,
              let genreId = resolvedStorage[bundleIdentifier]?.primaryGenreId else { return }
        ensureResolvingChart(genreId: genreId)
    }

    private func ensureResolvingChart(genreId: Int) {
        guard usesAppStoreInfo,
              chartStorage[genreId] == nil,
              chartsInFlight.contains(genreId) == false else { return }
        chartsInFlight.insert(genreId)
        Task {
            defer { chartsInFlight.remove(genreId) }
            if let positions = try? await lookup.chartPositions(genreId: genreId) {
                chartStorage[genreId] = positions
                noteChanged()
            }
        }
    }

    private func resolveOne(_ bundleIdentifier: String) async {
        defer { inFlight.remove(bundleIdentifier) }
        do {
            let metadata = try await lookup.metadata(forBundleIdentifier: bundleIdentifier)
            resolvedStorage[bundleIdentifier] = metadata
            noteChanged()
            ensureResolvingChart(bundleIdentifier: bundleIdentifier)
        } catch AppCategoryLookup.LookupError.notFound {
            // Apple genuinely has no listing for this bundle identifier. That
            // is an answer rather than a failure, and it will not change, so
            // there is nothing to gain by asking again.
            permanentMisses.insert(bundleIdentifier)
        } catch {
            // A 403, a timeout, or no network. None of those say anything
            // about whether the app exists, and treating them as permanent
            // let one bad moment blank out App Store metadata - real names,
            // ratings, categories, chart positions - for every app touched by
            // it, for the rest of the session. Deliberately not recorded, so
            // the next screen that needs this app tries again.
        }
    }

    // MARK: Change batching

    /// Announces a batch of resolutions once the window closes, and flushes
    /// the disk cache on the same schedule.
    ///
    /// Writing the cache per resolution meant re-encoding the entire
    /// dictionary - thousands of entries, growing - once per lookup, so a
    /// single browse session rewrote it two hundred times. Both the redraw
    /// and the write want the same batching, so they share one window.
    private func noteChanged() {
        cacheIsDirty = true
        guard !isCoalescing else { return }
        isCoalescing = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            self.isCoalescing = false
            if self.cacheIsDirty {
                self.cacheIsDirty = false
                self.saveCache()
            }
            self.revision &+= 1
        }
    }

    // MARK: Persistence

    private nonisolated static func readCache(_ cacheFile: URL) -> [String: AppStoreMetadata] {
        guard let data = try? Data(contentsOf: cacheFile),
              let decoded = try? JSONDecoder().decode([String: AppStoreMetadata].self, from: data)
        else { return [:] }
        // Entries cached before a field was added decode with that field nil
        // and would never gain it, since a cache hit skips the lookup
        // entirely. Dropping them lets the next view re-resolve them whole.
        //
        // Each new field checked here invalidates every older entry, so the
        // list is deliberately short: only fields a screen genuinely cannot
        // work without belong in it.
        return decoded.filter { $0.value.primaryGenreId != nil && $0.value.trackName != nil }
    }

    /// Encoded and written off the main thread. The dictionary holds thousands
    /// of entries, encoding it took a second of main-thread time in the
    /// profile, and it ran every few seconds for as long as lookups streamed
    /// in - each one a visible stall. The snapshot is a value copy, so nothing
    /// is shared with the thread that does the work.
    private func saveCache() {
        saveGeneration &+= 1
        let generation = saveGeneration
        let snapshot = resolvedStorage
        let file = cacheFile
        Task.detached(priority: .utility) {
            await CacheWriter.shared.write(snapshot, to: file, generation: generation)
        }
    }

    private var saveGeneration = 0
}

/// Writes the metadata cache one snapshot at a time, newest wins: a write
/// that was queued behind a newer one is skipped rather than landing after it.
private actor CacheWriter {
    static let shared = CacheWriter()
    private var lastWritten = 0

    func write(_ snapshot: [String: AppStoreMetadata], to url: URL, generation: Int) {
        guard generation > lastWritten else { return }
        lastWritten = generation
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
