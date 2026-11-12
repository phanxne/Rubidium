//
//  TweakCatalogStore.swift
//  Rubidium
//
//  Owns the hosted tweak catalog: loads the cached copy at launch, refreshes
//  from the network at most once an interval (or on demand), and answers
//  "which tweaks fit this app?" for the rest of the app.
//
//  The cache is a plain JSON file plus a tiny sidecar holding the conditional-
//  fetch validators, so a launch with no network still has the last catalog and
//  a launch with an unchanged catalog costs one 304.
//

import Combine
import Foundation

@MainActor
final class TweakCatalogStore: ObservableObject {

    /// The catalog is re-fetched at most this often unless explicitly refreshed.
    static let refreshInterval: TimeInterval = 6 * 60 * 60

    /// Where the hosted catalog lives: raw.githubusercontent.com off the
    /// `phanxne/rubidium-tweak-catalog` repo's `main` branch, so publishing a
    /// new catalog.json there is a plain git push, no server to run.
    static let defaultCatalogURL = URL(string:
        "https://raw.githubusercontent.com/phanxne/rubidium-tweak-catalog/main/catalog.json")!

    @Published private(set) var catalog: TweakCatalog?
    @Published private(set) var isRefreshing = false
    @Published var lastError: String?

    private let fetcher: TweakCatalogFetcher
    private let catalogURL: URL

    private var lastFetch: Date?
    private var etag: String?
    private var lastModified: String?

    private var catalogFile: URL { Paths.tweakCatalog.appendingPathComponent("catalog.json") }
    private var validatorsFile: URL { Paths.tweakCatalog.appendingPathComponent("validators.json") }

    init(fetcher: TweakCatalogFetcher = .shared,
         catalogURL: URL = TweakCatalogStore.defaultCatalogURL) {
        self.fetcher = fetcher
        self.catalogURL = catalogURL
        loadCache()
    }

    // MARK: Reading

    /// Whether the catalog knows any tweaks for this stock app.
    func hasTweaks(forBundleIdentifier bundleID: String) -> Bool {
        catalog?.entry(forBundleIdentifier: bundleID) != nil
    }

    /// Version-fit, dependency-closed, injection-ordered tweaks for an app.
    func compatibleTweaks(forBundleIdentifier bundleID: String,
                          appVersion: String?) -> [TweakDefinition] {
        catalog?.compatibleTweaks(forBundleIdentifier: bundleID,
                                  appVersion: appVersion) ?? []
    }

    // MARK: Refresh

    /// Refreshes if the interval has elapsed (or `force`). A 304 or a network
    /// failure both leave the current catalog untouched.
    func refreshIfStale(force: Bool = false) async {
        if !force, let lastFetch, Date().timeIntervalSince(lastFetch) < Self.refreshInterval {
            return
        }
        await refresh()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // Cleared at the start of the attempt, not left for a success to
        // clear: without this, a failed refresh's alert kept re-presenting
        // on every later body pass that read `lastError`, even after a
        // subsequent refresh had already succeeded - the binding only
        // cleared it when the user dismissed the alert.
        lastError = nil

        do {
            var result = try await fetcher.fetch(url: catalogURL,
                                                 etag: etag,
                                                 lastModified: lastModified)
            // A 304 only means "you already have it". With no catalog in hand
            // (cache purged, undecodable, or a failed write) that would leave
            // the store empty until upstream changes, so drop the validators
            // and ask for the full body once.
            if !result.isModified, catalog == nil {
                etag = nil
                lastModified = nil
                result = try await fetcher.fetch(url: catalogURL,
                                                 etag: nil,
                                                 lastModified: nil)
            }
            lastFetch = Date()

            guard result.isModified else {
                // 304: the catalog itself is still current, but `lastFetch`
                // moving forward has to reach disk too, or `refreshIfStale`
                // reads back the *previous* modified-fetch's timestamp on the
                // next launch and re-requests immediately regardless of the
                // interval.
                persistValidators()
                return
            }

            catalog = result.catalog
            etag = result.etag
            lastModified = result.lastModified
            persist(result.catalog)
        } catch {
            // Keep whatever cached catalog we already have; only surface the
            // error so a manual refresh can report it.
            lastError = error.localizedDescription
        }
    }

    // MARK: Cache

    private func loadCache() {
        if let data = try? Data(contentsOf: catalogFile),
           let cached = try? Self.decoder.decode(TweakCatalog.self, from: data),
           cached.schemaVersion <= TweakCatalog.supportedSchemaVersion {
            catalog = cached
        }
        // Validators describe the cached catalog, so they are only meaningful
        // when that catalog loaded. Otherwise the next request would be
        // conditional on a body we do not have.
        if catalog != nil,
           let data = try? Data(contentsOf: validatorsFile),
           let validators = try? JSONDecoder().decode(CachedValidators.self, from: data) {
            etag = validators.etag
            lastModified = validators.lastModified
            lastFetch = validators.lastFetch
        }
    }

    private func persist(_ catalog: TweakCatalog) {
        // Only record the validators when the catalog body reached disk;
        // otherwise a later launch would send If-None-Match for a file it
        // does not have.
        guard let data = try? Self.encoder.encode(catalog),
              (try? data.write(to: catalogFile, options: .atomic)) != nil else {
            try? FileManager.default.removeItem(at: validatorsFile)
            return
        }
        persistValidators()
    }

    private func persistValidators() {
        let validators = CachedValidators(etag: etag,
                                          lastModified: lastModified,
                                          lastFetch: lastFetch)
        if let data = try? JSONEncoder().encode(validators) {
            try? data.write(to: validatorsFile, options: .atomic)
        }
    }

    private struct CachedValidators: Codable {
        var etag: String?
        var lastModified: String?
        var lastFetch: Date?
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
