//
//  Paths.swift
//  Rubidium
//
//  Every on-disk location the app uses, in one place.
//
//  Originals are kept indefinitely and only removed by the user from the
//  Storage screen, so they live in Application Support (backed up, never purged
//  by the system) rather than Caches.
//

import Foundation

enum Paths {

    private static let fm = FileManager.default

    // MARK: Roots

    static var applicationSupport: URL {
        let url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rubidium", isDirectory: true)
        ensure(url)
        return url
    }

    static var caches: URL {
        let url = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rubidium", isDirectory: true)
        ensure(url)
        return url
    }

    /// Visible in Files when UIFileSharingEnabled is set - used for exporting
    /// signed IPAs the user asked to keep.
    static var documents: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: Persistent stores

    /// Unsigned IPAs, retained so an app can be re-signed when its certificate
    /// expires without re-downloading it.
    static var originals: URL { subdirectory("Originals") }

    /// Where a background download writes, and where its record lives.
    ///
    /// Deliberately not a scratch directory: those are purged at launch, and a
    /// background download is expected to still be running - or already
    /// finished and waiting to be filed - when the next launch happens.
    static var downloads: URL { subdirectory("Downloads") }

    /// Signed output awaiting install.
    static var signed: URL { subdirectory("Signed") }

    /// Imported `.mobileprovision` files. Not secret - the p12 and its password
    /// live in the Keychain instead.
    static var profiles: URL { subdirectory("Profiles") }

    /// Cached repository icons and screenshots.
    static var imageCache: URL { subdirectory("Images", in: caches) }

    /// Icons extracted from imported/signed IPAs, one PNG per Library item
    /// named after its id. Regenerable from the IPA, so this lives in Caches
    /// rather than alongside the originals.
    static var libraryIcons: URL { subdirectory("LibraryIcons", in: caches) }

    /// Exported signing logs.
    static var logs: URL { subdirectory("Logs") }

    /// Imported tweaks - one subdirectory per tweak, plus index.json.
    static var tweaks: URL { subdirectory("Tweaks") }

    /// Cached copy of the hosted tweak catalog (catalog.json) plus its
    /// conditional-fetch validators. Regenerable from the network, so Caches.
    static var tweakCatalog: URL { subdirectory("TweakCatalog", in: caches) }

    /// Downloaded GitHub release assets for catalog tweaks, keyed by asset id.
    /// Re-downloadable, so Caches.
    static var tweakAssets: URL { subdirectory("TweakAssets", in: caches) }

    /// Resolved bundle-identifier -> App Store category lookups. Regenerable
    /// from iTunes, but re-earning 15k lookups on every launch is wasteful,
    /// so this persists in Application Support rather than Caches.
    static var appCategories: URL { subdirectory("AppCategories") }

    /// Signing option defaults, named presets and per-app overrides.
    static var options: URL { subdirectory("Options") }

    /// Custom entitlements plists. A file picked in Files is only readable while
    /// its security scope is held, so it is copied here to survive the pick.
    static var entitlements: URL { subdirectory("Entitlements") }

    // MARK: Scratch

    /// A fresh working directory for one signing run. The caller owns it and
    /// must remove it; `SigningService` does so even on failure.
    static func makeScratchDirectory(name: String = UUID().uuidString) -> URL {
        let url = caches
            .appendingPathComponent("Work", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        ensure(url)
        return url
    }

    /// Removes leftover scratch directories from a previous run that crashed or
    /// was killed mid-sign. Called once at launch.
    static func purgeStaleScratchDirectories() {
        let work = caches.appendingPathComponent("Work", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries {
            try? fm.removeItem(at: entry)
        }
    }

    // MARK: Helpers

    static func sizeOfDirectory(_ url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: url,
                                             includingPropertiesForKeys: [.fileSizeKey,
                                                                          .isRegularFileKey])
        else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true, let size = values?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func subdirectory(_ name: String, in parent: URL? = nil) -> URL {
        let url = (parent ?? applicationSupport).appendingPathComponent(name, isDirectory: true)
        ensure(url)
        return url
    }

    private static func ensure(_ url: URL) {
        guard !fm.fileExists(atPath: url.path) else { return }
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)

        // Originals can run to several GB; keeping them out of iCloud backup is
        // the difference between a usable backup and a broken one.
        if url.path.contains("/Rubidium/Originals")
            || url.path.contains("/Rubidium/Signed")
            || url.path.contains("/Rubidium/Downloads") {
            var mutable = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutable.setResourceValues(values)
        }
    }
}
