//
//  TweakCatalog.swift
//  Rubidium
//
//  The hosted mapping from a stock app to the open-source tweaks that can be
//  merged into it. Fetched from a Rubidium-controlled catalog.json, cached on
//  disk, and matched against an app the user already has.
//
//  This is metadata only: it names where a tweak's dylib lives (a GitHub
//  release asset) and which app versions it fits. Fetching the asset and doing
//  the injection is a later phase; nothing here touches a binary.
//

import Foundation

// MARK: - Wire format

/// The whole catalog document. `schemaVersion` lets the client refuse a
/// format it is too old to understand instead of silently mis-parsing.
struct TweakCatalog: Codable, Equatable {
    var schemaVersion: Int
    var updatedAt: Date?
    var entries: [TweakCatalogEntry]

    /// The highest `schemaVersion` this build knows how to read.
    static let supportedSchemaVersion = 1
}

/// Every tweak known for a single stock app, keyed by its bundle identifier.
struct TweakCatalogEntry: Codable, Equatable, Identifiable {
    /// Bundle identifier of the *stock* app the tweaks apply to
    /// (e.g. "com.google.ios.youtube").
    var bundleIdentifier: String
    /// Human name for display when the app isn't in a known repo.
    var appName: String
    var tweaks: [TweakDefinition]

    var id: String { bundleIdentifier }
}

/// One injectable tweak sourced from a GitHub release.
struct TweakDefinition: Codable, Equatable, Identifiable {
    /// Stable slug, unique within an entry (e.g. "uyou", "ryd").
    var id: String
    var name: String
    var summary: String?

    /// "owner/repo" on GitHub. The latest release is resolved at fetch time.
    var repo: String
    /// Regex matched against release asset names to pick the dylib/deb
    /// (e.g. "^uYouPlus.*\\.dylib$"). First match wins.
    var assetPattern: String

    /// Inclusive app-version bounds this tweak is known to fit. Both optional;
    /// nil means "no lower/upper bound".
    var minAppVersion: String?
    var maxAppVersion: String?

    /// Lower number injects earlier. ElleKit and other substrate shims must
    /// load before the tweaks that depend on them, so they carry a small value.
    var injectOrder: Int

    /// Other tweak ids in the same entry this one needs (e.g. an ElleKit shim).
    var requires: [String]?

    /// Whether the tweak is opt-in-risky enough to warn about before enabling.
    var isExperimental: Bool?

    /// True when this tweak fits the given stock-app version. An absent version
    /// on either side is treated as unbounded.
    func fitsAppVersion(_ version: String?) -> Bool {
        guard let version, !version.isEmpty else {
            // No app version to check against: only accept a fully-unbounded
            // tweak, so we never claim a version-specific tweak "fits" blindly.
            return minAppVersion == nil && maxAppVersion == nil
        }
        if let minAppVersion,
           version.compare(minAppVersion, options: .numeric) == .orderedAscending {
            return false
        }
        if let maxAppVersion,
           version.compare(maxAppVersion, options: .numeric) == .orderedDescending {
            return false
        }
        return true
    }
}

// MARK: - Matching

extension TweakCatalog {

    /// The entry for a given stock-app bundle identifier, if the catalog has one.
    func entry(forBundleIdentifier bundleID: String) -> TweakCatalogEntry? {
        entries.first { $0.bundleIdentifier == bundleID }
    }

    /// Tweaks for an app at a specific version, already filtered to what fits
    /// and sorted into injection order. `requires` dependencies that are absent
    /// or themselves unfit are pulled along so the caller gets a loadable set;
    /// resolving load order across them is the injector's job in a later phase.
    func compatibleTweaks(forBundleIdentifier bundleID: String,
                          appVersion: String?) -> [TweakDefinition] {
        guard let entry = entry(forBundleIdentifier: bundleID) else { return [] }

        let fitting = entry.tweaks.filter { $0.fitsAppVersion(appVersion) }
        // `uniquingKeysWith` rather than `uniqueKeysWithValues`, which traps on
        // a duplicate key. `id` is documented as unique within an entry, but
        // the catalog is remote JSON nobody here validates, so a typo upstream
        // would abort the process - and because TweakCatalogStore caches the
        // document to disk, that crash would then reproduce on every launch
        // until the file was fixed at the source.
        let byID = Dictionary(entry.tweaks.map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })

        // Pull in required shims even if they were filtered out by version, so
        // a tweak never ends up injected without its dependency.
        var selected: [String: TweakDefinition] = [:]
        func add(_ tweak: TweakDefinition) {
            guard selected[tweak.id] == nil else { return }
            selected[tweak.id] = tweak
            for requirement in tweak.requires ?? [] {
                if let dependency = byID[requirement] { add(dependency) }
            }
        }
        fitting.forEach(add)

        return selected.values.sorted {
            $0.injectOrder != $1.injectOrder
                ? $0.injectOrder < $1.injectOrder
                : $0.id < $1.id
        }
    }
}
