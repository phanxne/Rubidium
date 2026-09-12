//
//  UpdateChecker.swift
//  Rubidium
//
//  Matches what Rubidium installed against what repositories now carry.
//
//  The hard part is not comparing version strings, it is deciding what counts
//  as "the same app". A bundle identifier does not: `com.burbn.instagram` is
//  carried by dozens of separately-curated mods across repositories, and
//  offering the newest of *those* as an update to the one installed would
//  quietly swap the user's build for somebody else's. So identity is narrowed
//  as far as the install record allows - same repository, then same listing
//  name - before any version is compared.
//

import Foundation

struct AvailableUpdate: Identifiable, Equatable {
    /// What is on the device now.
    let installed: InstalledApp
    /// The repository listing the newer build came from.
    let build: BrowseApp
    let newVersion: AltAppVersion

    var id: String { installed.bundleIdentifier }
    var installedVersion: String? { installed.version }

    static func == (lhs: AvailableUpdate, rhs: AvailableUpdate) -> Bool {
        lhs.installed.id == rhs.installed.id
            && lhs.build.id == rhs.build.id
            && lhs.newVersion.id == rhs.newVersion.id
    }
}

enum UpdateChecker {

    /// Every installed app a repository now carries a newer build of.
    ///
    /// Newest first, so the most recently released update leads.
    ///
    /// `listingNames` maps a Library item's id to the repository's own name
    /// for the listing it came from. The caller supplies it because only the
    /// Library has it: an install record stores the name read out of the
    /// *archive*, and for a modded build that is the app's name rather than
    /// the listing's - see `narrow`.
    static func updates(installed: [InstalledApp],
                        catalog: [BrowseApp],
                        listingNames: [UUID: String] = [:]) -> [AvailableUpdate] {
        let byBundleIdentifier = Dictionary(grouping: catalog,
                                            by: { $0.app.bundleIdentifier })

        return installed.compactMap { app -> AvailableUpdate? in
            guard let candidates = byBundleIdentifier[app.bundleIdentifier] else { return nil }
            let listingName = app.libraryItemID.flatMap { listingNames[$0] }
            return update(for: app, among: candidates, listingName: listingName)
        }
        .sorted { left, right in
            switch (left.newVersion.date, right.newVersion.date) {
            case let (l?, r?): return l > r
            case (_?, nil):    return true
            case (nil, _?):    return false
            case (nil, nil):
                return left.installed.installedAt > right.installed.installedAt
            }
        }
    }

    private static func update(for app: InstalledApp,
                               among candidates: [BrowseApp],
                               listingName: String?) -> AvailableUpdate? {
        // An install with no recorded version cannot be compared against
        // anything. Claiming an update would be a guess, and a guess here
        // costs the user a re-sign and a re-install.
        guard let installedVersion = app.version, !installedVersion.isEmpty else { return nil }

        let sameApp = narrow(candidates, to: app, listingName: listingName)
        guard !sameApp.isEmpty else { return nil }

        // The best build is the one carrying the newest version this device
        // can actually run; an update it cannot install is not an update.
        //
        // Compatibility is filtered here rather than read off
        // `latestCompatibleVersion`, which deliberately falls back to the
        // first entry when nothing fits - the right answer for a detail page
        // that still wants something to show, the wrong one for a prompt to
        // go install something.
        let best = sameApp.compactMap { candidate -> (BrowseApp, AltAppVersion)? in
            candidate.app.versions
                .first { $0.isCompatibleWithCurrentDevice }
                .map { (candidate, $0) }
        }
        .max { isOlder($0.1.version, than: $1.1.version) }

        guard let (build, version) = best,
              isOlder(installedVersion, than: version.version) else { return nil }

        return AvailableUpdate(installed: app, build: build, newVersion: version)
    }

    /// Narrows a bundle identifier's builds down to the one the user actually
    /// installed.
    ///
    /// The repository name is a soft filter: an older install record may not
    /// have one, and refusing to ever update those would be worse than
    /// comparing across repositories.
    ///
    /// The listing name is a hard one. If no build carries the installed
    /// app's name, the honest answer is that this mod is no longer listed -
    /// not that some other mod of the same app will do. The two costs are not
    /// comparable: a missed update means updating by hand, while a wrong one
    /// silently replaces the user's build with a stranger's. A curator who
    /// renames a listing between versions therefore stops offering updates
    /// through this path, and the switch has to be made deliberately.
    ///
    /// Which name to compare against is the part that was wrong. An install
    /// record's `displayName` is read out of the archive - "Instagram" - while
    /// a repository listing is named by its curator - "IGRocketRegram_1.0-b7".
    /// Comparing those two matched nothing for any build whose listing was not
    /// named after the app, which is nearly every modded one, so no update was
    /// ever offered for exactly the builds this app exists to manage. The
    /// repository's name for the listing is recorded, on the Library item the
    /// install came from, and `listingName` is it.
    ///
    /// Both names are accepted rather than only the recorded one. They are the
    /// same string for a cleanly-named repository, the recorded one is absent
    /// for anything imported from Files, and accepting either widens nothing:
    /// every candidate still has to carry a name the user has already seen on
    /// this install.
    private static func narrow(_ candidates: [BrowseApp],
                               to app: InstalledApp,
                               listingName: String?) -> [BrowseApp] {
        var narrowed = candidates

        if let sourceName = app.sourceName {
            let sameSource = narrowed.filter { $0.sourceName == sourceName }
            if !sameSource.isEmpty { narrowed = sameSource }
        }

        let names = Set([listingName, app.displayName]
            .compactMap { $0 }
            .filter { !$0.isEmpty })

        guard !names.isEmpty else { return narrowed }
        return narrowed.filter { names.contains($0.app.name) }
    }

    /// Numeric string comparison, matching how the rest of the app orders
    /// version strings: "1.10" sorts above "1.9", not below it.
    private static func isOlder(_ lhs: String, than rhs: String) -> Bool {
        lhs.compare(rhs, options: .numeric) == .orderedAscending
    }
}
