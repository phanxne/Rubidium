//
//  SourceStore.swift
//  Rubidium
//
//  Owns added repositories: persistence, refresh, and the aggregated app list.
//

import Combine
import CoreData
import CryptoKit
import Foundation

// MARK: - View models

struct StoredSource: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let subtitle: String?
    let localizedDescription: String?
    let iconURL: URL?
    let headerURL: URL?
    let website: URL?
    let tintColor: String?
    let isNSFW: Bool
    let lastRefreshed: Date?
    let appCount: Int
    let featuredAppIDs: [String]
    /// Which build's parser wrote this source's rows. See
    /// `SourceStore.parserGeneration`.
    var parserGeneration: Int32 = 0
}

/// An app together with the repository it came from.
struct BrowseApp: Identifiable, Equatable, Codable {
    let app: AltApp
    let sourceID: UUID
    let sourceName: String
    /// The underlying CoreData row's own UUID - unique per listing, unlike
    /// (sourceID, bundleIdentifier), which collides whenever a repo lists
    /// more than one distinctly-named mod under the same bundle ID.
    let rowID: UUID

    var id: UUID { rowID }

    static func == (lhs: BrowseApp, rhs: BrowseApp) -> Bool { lhs.id == rhs.id }
}

enum SourceStoreError: LocalizedError {
    case duplicate(name: String)

    var errorDescription: String? {
        switch self {
        case .duplicate(let name):
            return "That repository is already added as \"\(name)\"."
        }
    }
}

// MARK: - Store

@MainActor
final class SourceStore: ObservableObject {

    /// Repositories are re-fetched at most this often unless explicitly refreshed.
    static let refreshInterval: TimeInterval = 60 * 60

    @Published private(set) var sources: [StoredSource] = []
    @Published private(set) var apps: [BrowseApp] = []
    @Published private(set) var refreshingSourceIDs: Set<UUID> = []
    @Published var lastError: String?

    /// Repositories the user has switched off.
    ///
    /// Kept in `UserDefaults` rather than as an attribute on `CDSource`. The
    /// Core Data model is built in code, so the entity list *is* the schema:
    /// adding one attribute changes the entity hash, `loadPersistentStores`
    /// then fails against the existing file, and the recovery path destroys
    /// the store - every repository and every download with it. A toggle is
    /// not worth that trade.
    ///
    /// A disabled repository still appears in `sources` (it has to, or there
    /// would be nothing to switch back on) but contributes no rows to `apps`,
    /// which is what every feed, search and count is built from.
    @Published private(set) var disabledSourceIDs: Set<UUID> = []

    /// Bumped every time `apps` is rebuilt, so a view can rebuild what it
    /// derives from the catalogue without diffing fifteen thousand listings.
    /// Counting `apps` is not enough: switching one repository off and another
    /// on can leave the count where it was.
    @Published private(set) var revision = 0

    /// False until the first background build of `apps` has landed. Before
    /// that an empty `apps` means "not read yet", not "no apps", and a screen
    /// that drew an empty or tiny catalogue then would flash a state that is
    /// untrue a second later.
    @Published private(set) var hasLoadedApps = false

    private let stack: CoreDataStack
    private let fetcher: SourceFetcher

    private static let disabledDefaultsKey = "SourceStore.disabledSourceIDs"

    init(stack: CoreDataStack = .shared, fetcher: SourceFetcher = .shared) {
        self.stack = stack
        self.fetcher = fetcher
        disabledSourceIDs = Self.loadDisabled()
        reload()
    }

    // MARK: Enabling

    func isEnabled(_ source: StoredSource) -> Bool {
        !disabledSourceIDs.contains(source.id)
    }

    func setEnabled(_ enabled: Bool, for source: StoredSource) {
        if enabled {
            disabledSourceIDs.remove(source.id)
        } else {
            disabledSourceIDs.insert(source.id)
        }
        Self.saveDisabled(disabledSourceIDs)
        reload()
    }

    private static func loadDisabled() -> Set<UUID> {
        let raw = UserDefaults.standard.stringArray(forKey: disabledDefaultsKey) ?? []
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    private static func saveDisabled(_ ids: Set<UUID>) {
        UserDefaults.standard.set(ids.map(\.uuidString), forKey: disabledDefaultsKey)
    }

    var isRefreshing: Bool { !refreshingSourceIDs.isEmpty }

    // MARK: Reading

    func reload() {
        let request = CDSource.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "sortIndex", ascending: true)]

        let rows = (try? stack.viewContext.fetch(request)) ?? []

        sources = rows.compactMap { row in
            guard let url = URL(string: row.url) else { return nil }
            return StoredSource(id: row.id,
                                url: url,
                                name: row.name ?? url.host ?? "Source",
                                subtitle: row.subtitle,
                                localizedDescription: row.summary,
                                iconURL: row.iconURL.flatMap(URL.init(string:)),
                                headerURL: row.headerURL.flatMap(URL.init(string:)),
                                website: row.website.flatMap(URL.init(string:)),
                                tintColor: row.tintColor,
                                isNSFW: row.isNSFW,
                                lastRefreshed: row.lastRefreshed,
                                appCount: (row.apps as? Set<CDStoreApp>)?.count ?? 0,
                                featuredAppIDs: Self.decodeStrings(row.featuredJSON),
                                parserGeneration: row.parserGeneration)
        }

        // The listings are built off the main thread. Faulting every stored app
        // of every repository and decoding its JSON took about a second and a
        // half of a 15,000-listing catalogue on the main thread at launch and
        // again after every refresh, which is a frozen screen for that long.
        // `sources` above is cheap and stays synchronous; `apps` and
        // `revision` follow when the build finishes.
        loadApps()
    }

    /// Bumped by each `loadApps`, so a build that finishes after a newer one
    /// began is dropped instead of overwriting fresher listings.
    private var loadGeneration = 0

    private func loadApps() {
        loadGeneration &+= 1
        let generation = loadGeneration
        let disabled = disabledSourceIDs
        let context = stack.newBackgroundContext()

        Task.detached(priority: .userInitiated) { [weak self] in
            // Disabled repositories contribute nothing here, so switching one
            // off empties it out of Discover, search and every count without
            // deleting anything.
            let built: [BrowseApp] = await context.perform {
                let request = CDSource.fetchRequest()
                request.sortDescriptors = [NSSortDescriptor(key: "sortIndex", ascending: true)]
                // Every app and every version is read below. Without this each
                // relationship faults on first touch: one SQL round trip per
                // app and another per app's versions, tens of thousands at launch.
                request.relationshipKeyPathsForPrefetching = ["apps", "apps.versions"]
                let rows = (try? context.fetch(request)) ?? []
                return rows.filter { !disabled.contains($0.id) }.flatMap { row -> [BrowseApp] in
                    let name = row.name ?? row.url
                    let stored = (row.apps as? Set<CDStoreApp>) ?? []
                    return stored
                        .map { BrowseApp(app: Self.makeApp($0), sourceID: row.id, sourceName: name, rowID: $0.id) }
                        .sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
                }
            }
            await MainActor.run {
                guard let self, generation == self.loadGeneration else { return }
                self.apps = built
                self.hasLoadedApps = true
                self.revision &+= 1
            }
        }
    }

    func apps(inSource id: UUID) -> [BrowseApp] {
        apps.filter { $0.sourceID == id }
            .sorted { Self.isNewer($0, than: $1) }
    }

    func source(id: UUID) -> StoredSource? {
        sources.first { $0.id == id }
    }

    /// Release-channel suffixes a repository appends to an app's own
    /// identifier. Only these: a suffix that names a *product* - "lite",
    /// "pro", "free" - is a different app with its own price and its own
    /// features, and folding those together would hide one behind the other.
    private static let channelSuffixes: Set<String> = [
        "beta", "alpha", "dev", "debug", "nightly", "canary",
        "preview", "staging", "testflight", "inhouse", "internal",
    ]

    /// The identifier of the app a build belongs to, rather than of the
    /// channel it was published on.
    ///
    /// `com.rileytestut.AltStore.Beta` and `com.rileytestut.AltStore` are one
    /// app, and listing them as two rows called "AltStore" is the duplicate
    /// people actually see - it is the marquee apps that ship betas, so it is
    /// the top of the list that looks broken.
    ///
    /// Stacked suffixes resolve too: `com.rileytestut.Delta.Lite.Beta` becomes
    /// `com.rileytestut.Delta.Lite`, which is its own app and stays that way.
    nonisolated static func canonicalIdentifier(_ bundleIdentifier: String) -> String {
        var components = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        // Never strip down to nothing: an identifier that is only a channel
        // word is not one this can improve on.
        while components.count > 2,
              let last = components.last,
              channelSuffixes.contains(last.lowercased()) {
            components.removeLast()
        }
        return components.joined(separator: ".")
    }

    /// Every build of this app, across every repository - including the ones
    /// published under a channel suffix, which is what puts an app's beta on
    /// the app's own page rather than on a second page of its own.
    ///
    /// `aggregatedApps` deliberately collapses these down to one entry for
    /// browsing, but they are not redundant copies: a single bundle
    /// identifier routinely covers dozens of distinct mods (different
    /// injected tweaks, different curators) each with their own versions.
    /// The detail page uses this to show what the collapse hid.
    func builds(forBundleIdentifier bundleIdentifier: String) -> [BrowseApp] {
        let canonical = Self.canonicalIdentifier(bundleIdentifier)
        return apps.filter { Self.canonicalIdentifier($0.app.bundleIdentifier) == canonical }
    }

    /// The apps repositories themselves nominate as featured, in the order
    /// their repository lists them. Repos publish this as a `featuredApps`
    /// array of bundle identifiers; until now nothing outside a single
    /// repository's own page read it.
    ///
    /// Resolved against the deduped list so a featured app opens the newest
    /// build of itself rather than whichever repo happened to feature it.
    func featuredApps(limit: Int = 12) -> [BrowseApp] {
        Self.featured(from: aggregatedApps(),
                      featuredIDs: sources.map(\.featuredAppIDs),
                      limit: limit)
    }

    /// See `aggregate`. `featuredIDs` is each source's own list, in order.
    nonisolated static func featured(from aggregated: [BrowseApp],
                                     featuredIDs: [[String]],
                                     limit: Int = 12) -> [BrowseApp] {
        // Canonical on both sides.
        //
        // `aggregate` collapses a build family onto its canonical identifier
        // and keeps whichever build wins, so the entry standing for
        // `com.rileytestut.AltStore` may carry the raw identifier
        // `…AltStore.Beta`, or the other way round. Keying this table on the
        // raw identifier and looking up a repository's nomination verbatim
        // therefore missed whenever the two spellings disagreed, and the
        // nomination was silently dropped from the hero rail. Deduping on the
        // raw string had the mirror problem: two repositories nominating the
        // same app under different channel spellings produced two cards.
        let newest = Dictionary(
            aggregated.map { (Self.canonicalIdentifier($0.app.bundleIdentifier), $0) },
            uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        var featured: [BrowseApp] = []

        for source in featuredIDs {
            for nominated in source {
                let bundleIdentifier = Self.canonicalIdentifier(nominated)
                guard seen.insert(bundleIdentifier).inserted,
                      let app = newest[bundleIdentifier] else { continue }
                featured.append(app)
                if featured.count >= limit { return featured }
            }
        }
        return featured
    }

    /// The most recently released builds across every repository. Already the
    /// natural order of `aggregatedApps`, so this is a window onto it rather
    /// than a second sort.
    func recentlyUpdated(limit: Int = 12) -> [BrowseApp] {
        Array(aggregatedApps().prefix(limit))
    }

    /// Every app across every repository, deduped by bundle identifier keeping
    /// the newest release. Two repos carrying the same app is common; showing
    /// it twice is not useful.
    func aggregatedApps(searchText: String = "",
                        compatibleOnly: Bool = false) -> [BrowseApp] {
        Self.aggregate(apps, searchText: searchText, compatibleOnly: compatibleOnly)
    }

    /// The same work, over an array handed in rather than the store's own.
    ///
    /// `nonisolated` so the Discover feed can run it on a background task:
    /// deduping and sorting a 15,000-listing catalogue took three seconds of
    /// blocked main thread at launch, and none of it touches the store's
    /// mutable state.
    /// Bumped whenever `AltSourceDecoding` starts reading a field it used to
    /// ignore, or reads one differently. Stored per source; a mismatch makes
    /// the next refresh unconditional so the JSON is parsed again rather than
    /// being told by a 304 that the copy we misread is still current.
    ///
    /// 2: privacy permissions, which only ever decoded from the dictionary
    ///    shape and so were empty for every source using AltStore's own array
    ///    of `{name, usageDescription}`.
    static let parserGeneration: Int32 = 2

    nonisolated static func aggregate(_ apps: [BrowseApp],
                                      searchText: String = "",
                                      compatibleOnly: Bool = false) -> [BrowseApp] {
        var newest: [String: BrowseApp] = [:]

        for candidate in apps {
            let key = Self.canonicalIdentifier(candidate.app.bundleIdentifier)
            guard let existing = newest[key] else {
                newest[key] = candidate
                continue
            }

            // A release build represents the app even when a beta of it is
            // newer, which it usually is - that is what a beta is. Betas are
            // still reachable: `builds(forBundleIdentifier:)` collects the
            // whole family, so they appear in the app's own picker.
            let candidateIsRelease = candidate.app.bundleIdentifier == key
            let existingIsRelease = existing.app.bundleIdentifier == key
            if candidateIsRelease != existingIsRelease {
                if candidateIsRelease { newest[key] = candidate }
                continue
            }

            if Self.isNewer(candidate, than: existing) {
                newest[key] = candidate
            }
        }

        var results = Array(newest.values)

        if compatibleOnly {
            results = results.filter {
                $0.app.latestCompatibleVersion?.isCompatibleWithCurrentDevice ?? false
            }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return results.sorted { Self.isNewer($0, than: $1) }
        }

        // Closest match first, newest first among equally close ones.
        let ranked: [(app: BrowseApp, rank: Int)] = results.compactMap { candidate in
            Self.matchRank(candidate, query: query).map { (candidate, $0) }
        }
        return ranked.sorted {
            $0.rank != $1.rank ? $0.rank < $1.rank : Self.isNewer($0.app, than: $1.app)
        }.map(\.app)
    }

    nonisolated private static func isNewer(_ lhs: BrowseApp, than rhs: BrowseApp) -> Bool {
        let left = lhs.app.latestVersion
        let right = rhs.app.latestVersion

        // Prefer a real date when both have one.
        if let leftDate = left?.date, let rightDate = right?.date {
            return leftDate > rightDate
        }
        // A dated release beats an undated one.
        if left?.date != nil { return true }
        if right?.date != nil { return false }
        // Otherwise fall back to version string ordering.
        return (left?.version ?? "").compare(right?.version ?? "", options: .numeric)
            == .orderedDescending
    }

    /// How closely a listing matches a search, lowest first, or nil when it
    /// does not match: the exact name, a name that starts with the term, a word
    /// in the name that does, any part of the name, the developer, the subtitle,
    /// the description, and last the bundle identifier or repository.
    nonisolated private static func matchRank(_ candidate: BrowseApp, query: String) -> Int? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let name = candidate.app.name
        let term = query.folding(options: options, locale: nil)
        let folded = name.folding(options: options, locale: nil)

        if folded == term { return 0 }
        if folded.hasPrefix(term) { return 1 }
        if folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains(where: { $0.hasPrefix(term) }) { return 2 }
        if folded.contains(term) { return 3 }

        func has(_ text: String?) -> Bool {
            text?.folding(options: options, locale: nil).contains(term) ?? false
        }
        if has(candidate.app.developerName) { return 4 }
        if has(candidate.app.subtitle) { return 5 }
        if has(candidate.app.localizedDescription) { return 6 }
        if has(candidate.app.bundleIdentifier) || has(candidate.sourceName) { return 7 }
        return nil
    }

    // MARK: Adding

    /// Adds a repository, fetching it before anything is persisted so a bad URL
    /// leaves no half-added entry behind.
    func add(urlString: String) async throws {
        guard let url = SourceFetcher.normalize(urlString) else {
            throw SourceFetchError.invalidURL
        }

        if let existing = sources.first(where: { $0.url == url }) {
            throw SourceStoreError.duplicate(name: existing.name)
        }

        let fetched = try await fetcher.fetch(url: url)

        let id = UUID()
        let context = stack.viewContext
        let row = CDSource(context: context)
        row.id = id
        row.url = url.absoluteString
        row.sortIndex = Int32(sources.count)

        apply(fetched, to: row, in: context)
        stack.saveViewContext()
        reload()
    }

    // MARK: Refreshing

    /// Refreshes one repository. `force` bypasses the TTL.
    func refresh(_ source: StoredSource, force: Bool = false) async {
        lastError = nil
        await performRefresh(source, force: force)
    }

    private func performRefresh(_ source: StoredSource, force: Bool) async {
        if !force,
           source.parserGeneration == Self.parserGeneration,
           let last = source.lastRefreshed,
           Date().timeIntervalSince(last) < Self.refreshInterval {
            return
        }

        refreshingSourceIDs.insert(source.id)
        defer { refreshingSourceIDs.remove(source.id) }
        // Not cleared here: `refreshAll` runs sources one after another, and
        // clearing per source wiped an earlier source's failure before the
        // user could see it. `refresh` clears for a single-source refresh and
        // `refreshAll` once before its loop.

        let request = CDSource.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", source.id as CVarArg)
        guard let row = try? stack.viewContext.fetch(request).first else { return }

        do {
            // Conditional headers are dropped when this build parses source
            // JSON differently than the build that stored these rows did -
            // see `parserGeneration`. A 304 is the server saying the bytes
            // have not changed, which is true and unhelpful: the bytes were
            // fine, it was our reading of them that was wrong, and without
            // this a decoder fix reaches nobody who already added the source.
            let isStale = row.parserGeneration != Self.parserGeneration
            let fetched = try await fetcher.fetch(url: source.url,
                                                  etag: isStale ? nil : row.etag,
                                                  lastModified: isStale ? nil : row.lastModified)

            // `delete(_:)` is synchronous on the main actor and can run while
            // the fetch above is suspended. Writing to the deleted row would
            // resurrect children pointing at it.
            guard !row.isDeleted, row.managedObjectContext != nil else { return }

            if fetched.isModified {
                apply(fetched, to: row, in: stack.viewContext)
            } else {
                // 304: contents are still current, just record the check.
                row.lastRefreshed = Date()
            }
            stack.saveViewContext()
            reload()
        } catch where Self.isCancellation(error) {
            // A pull to refresh is cancelled when its view goes away, for
            // example when a sheet opens over it. Nothing failed, and an alert
            // saying "cancelled" blamed the repository for it.
            return
        } catch {
            lastError = "\(source.name): \(error.localizedDescription)"
        }
    }

    /// Whether `error` only says the work was stopped, rather than that it went
    /// wrong.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    func refreshAll(force: Bool = false) async {
        // Cleared once per pass, not per source (see `refresh`). Left in place
        // a failed refresh's alert re-presented on the next body pass even
        // after a later refresh had succeeded.
        lastError = nil
        for source in sources {
            await performRefresh(source, force: force)
        }
    }

    // MARK: Deleting

    func delete(_ source: StoredSource) {
        // Otherwise the id lingers in the disabled set, and a repository added
        // back later comes back already switched off for no visible reason.
        if disabledSourceIDs.remove(source.id) != nil {
            Self.saveDisabled(disabledSourceIDs)
        }
        let request = CDSource.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", source.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            // Apps and news cascade from the relationship delete rules.
            stack.viewContext.delete(row)
        }

        // `add` assigns a new source `sources.count`, which after a delete is
        // no longer one past every existing index - it collides with
        // whichever row already held it. `reload()` sorts on `sortIndex`, so
        // two tied rows come back in whatever order Core Data happens to
        // return, and the list order drifts between launches for no visible
        // reason. Renumbering the survivors sequentially closes the gap the
        // delete left, so the next `add` lands on a genuinely free index.
        let remaining = CDSource.fetchRequest()
        remaining.sortDescriptors = [NSSortDescriptor(key: "sortIndex", ascending: true)]
        for (index, row) in ((try? stack.viewContext.fetch(remaining)) ?? []).enumerated() {
            row.sortIndex = Int32(index)
        }

        stack.saveViewContext()
        reload()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        var ordered = sources
        ordered.move(fromOffsets: offsets, toOffset: destination)

        let request = CDSource.fetchRequest()
        let rows = (try? stack.viewContext.fetch(request)) ?? []
        for (index, item) in ordered.enumerated() {
            rows.first { $0.id == item.id }?.sortIndex = Int32(index)
        }
        stack.saveViewContext()
        reload()
    }

    // MARK: Persistence mapping

    private func apply(_ fetched: FetchedSource,
                       to row: CDSource,
                       in context: NSManagedObjectContext) {
        let source = fetched.source

        row.name = source.name
        row.identifier = source.identifier
        row.subtitle = source.subtitle
        row.summary = source.localizedDescription
        row.iconURL = source.iconURL?.absoluteString
        row.headerURL = source.headerURL?.absoluteString
        row.website = source.website?.absoluteString
        row.tintColor = source.tintColor
        row.isNSFW = source.isNSFW
        row.lastRefreshed = Date()
        row.parserGeneration = Self.parserGeneration
        row.etag = fetched.etag
        row.lastModified = fetched.lastModified
        row.featuredJSON = Self.encodeStrings(source.featuredAppIDs)

        // Replace wholesale rather than diffing. A repository is a full
        // snapshot, and apps do get removed from them.
        for existing in (row.apps as? Set<CDStoreApp>) ?? [] {
            context.delete(existing)
        }
        for existing in (row.news as? Set<CDNewsItem>) ?? [] {
            context.delete(existing)
        }

        // Many listings in one repository can share a bundle identifier and
        // name (separate mods of the same app), so the id also carries the
        // occurrence index of that pair. Stable across refreshes as long as
        // the repository keeps listing them in the same order.
        var occurrences: [String: Int] = [:]
        for app in source.apps {
            let appRow = CDStoreApp(context: context)
            // Deterministic rather than random: this row is deleted and
            // recreated on every refresh, and `BrowseApp.id` is this id, so a
            // random one meant an unchanged listing still lost its identity
            // hourly. Every `ForEach` watching the aggregated list diffed the
            // whole thing as removed-and-reinserted, and anything holding a
            // `BrowseApp` across a refresh - `AvailableUpdate`, the "Other
            // builds" switch-in-progress state - silently stopped matching.
            // Same (repository, bundle identifier, listing name) always
            // yields the same id; a listing that is genuinely new or renamed
            // still gets a fresh one, which is the correct outcome.
            let pairKey = "\(app.bundleIdentifier)\u{0}\(app.name)"
            let occurrence = occurrences[pairKey, default: 0]
            occurrences[pairKey] = occurrence + 1
            appRow.id = Self.deterministicID(sourceID: row.id,
                                             bundleIdentifier: app.bundleIdentifier,
                                             name: app.name,
                                             occurrence: occurrence)
            appRow.bundleIdentifier = app.bundleIdentifier
            appRow.name = app.name
            appRow.developerName = app.developerName
            appRow.subtitle = app.subtitle
            appRow.localizedDescription = app.localizedDescription
            appRow.iconURL = app.iconURL?.absoluteString
            appRow.tintColor = app.tintColor
            appRow.category = app.category
            appRow.screenshotsJSON = Self.encode(app.screenshots)
            appRow.permissionsJSON = Self.encode(app.permissions)
            appRow.isPatreonGated = app.isPatreonGated
            appRow.source = row

            for (index, version) in app.versions.enumerated() {
                let versionRow = CDAppVersion(context: context)
                versionRow.id = UUID()
                versionRow.version = version.version
                versionRow.buildVersion = version.buildVersion
                versionRow.marketingVersion = version.marketingVersion
                versionRow.date = version.date
                versionRow.localizedDescription = version.localizedDescription
                versionRow.downloadURL = version.downloadURL.absoluteString
                versionRow.size = version.size
                versionRow.minOSVersion = version.minOSVersion
                versionRow.maxOSVersion = version.maxOSVersion
                // Preserves source order, which determines "latest".
                versionRow.sortIndex = Int32(index)
                versionRow.app = appRow
            }
        }

        for item in source.news {
            let newsRow = CDNewsItem(context: context)
            newsRow.id = UUID()
            newsRow.identifier = item.identifier
            newsRow.title = item.title
            newsRow.caption = item.caption
            newsRow.date = item.date
            newsRow.tintColor = item.tintColor
            newsRow.imageURL = item.imageURL?.absoluteString
            newsRow.url = item.url?.absoluteString
            newsRow.appID = item.appID
            newsRow.source = row
        }
    }

    private nonisolated static func makeApp(_ row: CDStoreApp) -> AltApp {
        var app = AltApp(name: row.name, bundleIdentifier: row.bundleIdentifier)
        app.developerName = row.developerName
        app.subtitle = row.subtitle
        app.localizedDescription = row.localizedDescription
        app.iconURL = row.iconURL.flatMap(URL.init(string:))
        app.tintColor = row.tintColor
        app.category = row.category
        app.isPatreonGated = row.isPatreonGated
        app.screenshots = decode(ScreenshotSet.self, from: row.screenshotsJSON) ?? ScreenshotSet()
        app.permissions = decode(AltAppPermissions.self, from: row.permissionsJSON)
            ?? AltAppPermissions()

        let versions = (row.versions as? Set<CDAppVersion>) ?? []
        app.versions = versions
            .sorted { $0.sortIndex < $1.sortIndex }
            .compactMap { versionRow in
                guard let url = URL(string: versionRow.downloadURL) else { return nil }
                return AltAppVersion(version: versionRow.version,
                                     buildVersion: versionRow.buildVersion,
                                     marketingVersion: versionRow.marketingVersion,
                                     date: versionRow.date,
                                     localizedDescription: versionRow.localizedDescription,
                                     downloadURL: url,
                                     size: versionRow.size,
                                     minOSVersion: versionRow.minOSVersion,
                                     maxOSVersion: versionRow.maxOSVersion,
                                     sha256: nil)
            }
        return app
    }

    // MARK: JSON helpers

    private static func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeStrings(_ values: [String]) -> String? {
        encode(values)
    }

    private nonisolated static func decodeStrings(_ json: String?) -> [String] {
        decode([String].self, from: json) ?? []
    }

    // MARK: Stable identity

    /// A UUID that is always the same for the same (repository, bundle
    /// identifier, listing name), so a row's id survives being deleted and
    /// recreated on every refresh. Derived from a SHA-256 of the three
    /// fields rather than `UUID()`, and stamped as version 5 (name-based) so
    /// nothing downstream mistakes it for a randomly generated v4 id.
    private static func deterministicID(sourceID: UUID, bundleIdentifier: String, name: String,
                                        occurrence: Int = 0) -> UUID {
        let key = "\(sourceID.uuidString)\u{0}\(bundleIdentifier)\u{0}\(name)\u{0}\(occurrence)"
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return bytes.withUnsafeBufferPointer { NSUUID(uuidBytes: $0.baseAddress!) as UUID }
    }
}
