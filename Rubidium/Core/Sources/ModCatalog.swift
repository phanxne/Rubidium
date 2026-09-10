//
//  ModCatalog.swift
//  Rubidium
//
//  Turns a pile of listings that share a bundle identifier into the two
//  choices a person actually makes: which mod, and which version of it.
//
//  A bundle identifier is not an app here. `com.burbn.instagram` carries
//  hundreds of separately-curated builds across repositories, and the repo
//  format has no field that says which of them belong together - every one of
//  them is called "Instagram", published by whoever built it, carrying exactly
//  one version each. The only thing that distinguishes them is a handle at the
//  head of the free-text release note.
//
//  So a "mod" here is (repository, publisher handle, listing name), and its
//  versions are the several listings that share that key. Collapsing on
//  (repository, name) alone - which is what this replaces - merged three
//  hundred unrelated builds into one entry and then reported that it had a
//  single version, because each listing genuinely does.
//

import Foundation

/// One installable build: a listing plus the specific version chosen from it.
struct ModBuild: Identifiable, Hashable {

    let listing: BrowseApp
    let version: AltAppVersion

    var id: String { "\(listing.rowID.uuidString)-\(version.id)" }

    var displayVersion: String { version.displayVersion }
    var date: Date? { version.date }

    static func == (lhs: ModBuild, rhs: ModBuild) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Every build one person published of one app in one repository.
struct ModGroup: Identifiable, Hashable {

    let repoName: String
    /// The publisher's handle where the notes carry one, else the listing name.
    let name: String
    /// Newest first.
    let builds: [ModBuild]

    var id: String { "\(repoName)\u{0}\(name)" }
    var latest: ModBuild? { builds.first }

    /// The build to open the picker on.
    ///
    /// Newest compatible, but a release build in preference to a pre-release
    /// one even when the pre-release is newer - which it nearly always is,
    /// since that is what a beta is for. Collapsing an app's beta channel into
    /// the app (see `SourceStore.canonicalIdentifier`) is what put both in
    /// this one list, and it would be a poor trade if the side effect were
    /// that everyone got handed a beta by default.
    ///
    /// Betas stay one tap away in the version list, which is where opting into
    /// one belongs.
    var defaultBuild: ModBuild? {
        let compatible = builds.filter { $0.version.isCompatibleWithCurrentDevice }
        let pool = compatible.isEmpty ? builds : compatible
        return pool.first(where: \.isReleaseChannel) ?? pool.first
    }

    static func == (lhs: ModGroup, rhs: ModGroup) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension ModBuild {

    /// Whether this build was published under the app's own identifier rather
    /// than a channel suffix of it.
    var isReleaseChannel: Bool {
        let identifier = listing.app.bundleIdentifier
        return SourceStore.canonicalIdentifier(identifier) == identifier
    }
}

enum ModCatalog {

    /// The handle a build was published under, where its note carries one.
    ///
    /// Repo notes overwhelmingly take the shape "@handle | what changed", and
    /// the handle is the only per-build identity the format offers.
    static func publisher(from note: String?) -> String? {
        guard let note else { return nil }
        let head = note
            .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard head.hasPrefix("@"), head.count <= 40 else { return nil }
        return head
    }

    /// Separators a version number is allowed to sit between inside a name.
    private static let separators = CharacterSet(charactersIn: "_-. +")

    /// The listing's name with its own version number taken out of it.
    ///
    /// Most repositories bake the app version into the listing name -
    /// "Regram_1.0-b10_347.2.5", "FileBrowser_Pro_25.7", "Ignited_1.8.5" - and
    /// then publish each build as its own listing carrying exactly one version.
    /// Grouping on the raw name therefore produced one "mod" per version, every
    /// one of them reporting a single version, which is what made the version
    /// picker look permanently broken. Removing the version turns those back
    /// into what they are: one mod with a version history.
    ///
    /// Only the app's own version string is removed, and only where it stands
    /// alone between separators. A mod's own version - EeveeSpotify's 5.9.5,
    /// against an app version of 9.0.36 - is part of its name and stays.
    static func strippingVersion(from name: String, version: String) -> String {
        guard version.count >= 3 else { return name }

        let candidates = [version,
                          "v" + version,
                          version.replacingOccurrences(of: ".", with: "_"),
                          version.replacingOccurrences(of: ".", with: "-")]
            .sorted { $0.count > $1.count }

        for candidate in candidates {
            guard let found = name.range(of: candidate, options: .caseInsensitive) else { continue }

            let precededOK = found.lowerBound == name.startIndex
                || String(name[name.index(before: found.lowerBound)]).rangeOfCharacter(from: separators) != nil
            let followedOK = found.upperBound == name.endIndex
                || String(name[found.upperBound]).rangeOfCharacter(from: separators) != nil
            guard precededOK, followedOK else { continue }

            var stripped = name
            stripped.removeSubrange(found)
            // "Picsart__Cracked" and a trailing "Ignited_" both come out of the
            // removal; tidy the seams rather than showing them.
            while let run = stripped.range(of: "[_\\-. +]{2,}", options: .regularExpression) {
                stripped.replaceSubrange(run, with: "_")
            }
            stripped = stripped.trimmingCharacters(in: separators)
            if stripped.count >= 2 { return stripped }
        }
        return name
    }

    /// Groups listings into mods, newest build first within each.
    static func groups(for listings: [BrowseApp]) -> [ModGroup] {
        var byKey: [String: (repoName: String, name: String, builds: [ModBuild])] = [:]

        for listing in listings {
            for version in listing.app.versions {
                let name = publisher(from: version.localizedDescription)
                    ?? strippingVersion(from: listing.app.name, version: version.version)
                let key = "\(listing.sourceName)\u{0}\(name)"
                let build = ModBuild(listing: listing, version: version)
                byKey[key, default: (listing.sourceName, name, [])].builds.append(build)
            }
        }

        return byKey.values
            .map { entry in
                ModGroup(repoName: entry.repoName,
                         name: entry.name,
                         builds: entry.builds.sorted(by: isNewer))
            }
            // Most-built first inside a repository: a curator with forty builds
            // of an app is a more useful default than one with a single stale
            // upload, and repositories stay together so the two-step choice
            // (repository, then mod) still reads top to bottom.
            .sorted {
                if $0.repoName != $1.repoName {
                    return $0.repoName.localizedCaseInsensitiveCompare($1.repoName) == .orderedAscending
                }
                if $0.builds.count != $1.builds.count { return $0.builds.count > $1.builds.count }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    /// Repository names in the order `groups` returns them, without duplicates.
    static func repoNames(in groups: [ModGroup]) -> [String] {
        var seen: Set<String> = []
        return groups.compactMap { seen.insert($0.repoName).inserted ? $0.repoName : nil }
    }

    private static func isNewer(_ lhs: ModBuild, _ rhs: ModBuild) -> Bool {
        if let left = lhs.version.date, let right = rhs.version.date, left != right {
            return left > right
        }
        if lhs.version.date != nil && rhs.version.date == nil { return true }
        if lhs.version.date == nil && rhs.version.date != nil { return false }
        return lhs.version.version.compare(rhs.version.version, options: .numeric) == .orderedDescending
    }
}
