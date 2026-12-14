//
//  TweakInstaller.swift
//  Rubidium
//
//  Ties the three tweak layers together for one app: ask the catalog which
//  tweaks fit, fetch each one's GitHub asset, import it into the on-device
//  tweak library, and hand back the dylib URLs in injection order - exactly
//  what SigningRequest.injectedDylibs wants.
//
//  This is the "auto-merge" half of the App Store -> tweaked IPA pipeline. It
//  does not sign or download the base IPA; the caller pairs these dylibs with a
//  user-supplied IPA and the existing signing flow.
//

import Foundation

@MainActor
final class TweakInstaller {

    private let catalog: TweakCatalogStore
    private let fetcher: TweakFetcher
    private let library: TweakStore

    init(catalog: TweakCatalogStore,
         library: TweakStore,
         fetcher: TweakFetcher = .shared) {
        self.catalog = catalog
        self.library = library
        self.fetcher = fetcher
    }

    /// Progress across the tweak set, for a caller that wants to show it.
    struct Progress {
        let completed: Int
        let total: Int
        let currentName: String
    }

    /// The resolved dylibs for an app, in injection order, plus which catalog
    /// tweaks they came from so the UI can list them. `tweakIDs` are the local
    /// `TweakStore` ids the catalog tweaks were imported as - exactly what
    /// `SigningOptions.injectedTweakIDs` takes, so a caller can hand this
    /// straight to the existing sign flow instead of threading dylib URLs
    /// through it separately.
    struct Resolution {
        let dylibs: [URL]
        let tweaks: [TweakDefinition]
        let tweakIDs: [UUID]
    }

    /// Whether the catalog offers anything for this app at all.
    func hasTweaks(forBundleIdentifier bundleID: String) -> Bool {
        catalog.hasTweaks(forBundleIdentifier: bundleID)
    }

    /// Fetches and imports every catalog tweak that fits `bundleID`@`appVersion`,
    /// returning their dylibs in injection order. A single tweak failing stops
    /// the run: a partially-merged app is worse than none, since the user
    /// expects the whole modification.
    func resolveDylibs(forBundleIdentifier bundleID: String,
                       appVersion: String?,
                       progress: ((Progress) -> Void)? = nil) async throws -> Resolution {
        let definitions = catalog.compatibleTweaks(forBundleIdentifier: bundleID,
                                                   appVersion: appVersion)
        guard !definitions.isEmpty else {
            return Resolution(dylibs: [], tweaks: [], tweakIDs: [])
        }

        var dylibs: [URL] = []
        var tweakIDs: [UUID] = []
        for (index, definition) in definitions.enumerated() {
            progress?(Progress(completed: index,
                               total: definitions.count,
                               currentName: definition.name))

            let asset = try await fetcher.fetch(definition)
            let tweak = try await library.importCatalogAsset(from: asset.fileURL,
                                                       definitionID: definition.id,
                                                       assetID: asset.assetID,
                                                       repo: definition.repo)
            dylibs.append(contentsOf: tweak.dylibURLs)
            tweakIDs.append(tweak.id)
        }

        progress?(Progress(completed: definitions.count,
                           total: definitions.count,
                           currentName: ""))

        return Resolution(dylibs: dylibs, tweaks: definitions, tweakIDs: tweakIDs)
    }
}
