//
//  ModCatalog.swift
//  Rubidium
//
//  The builds of one app, laid out for choosing between.
//
//  A bundle identifier is not an app here. `com.google.ios.youtube` is well
//  over a hundred separately-built mods in one repository, nearly all of them
//  called "YouTube", each carrying one version. The repo format says nothing
//  about which belong together, so this does not try to say. What every
//  repository does publish is a version, so the choice is a version, and then
//  whichever builds claim it.
//
//  Nothing here reads a name, a note or a handle for meaning. Those are
//  conventions of individual repositories, and a parser tuned to one is wrong
//  on the next. Text a publisher wrote is shown as written.
//

import Foundation

/// One installable build: a listing plus the specific version chosen from it.
struct ModBuild: Identifiable, Hashable {

    let listing: BrowseApp
    let version: AltAppVersion

    var id: String { "\(listing.rowID.uuidString)-\(version.id)" }

    var displayVersion: String { version.displayVersion }
    var date: Date? { version.date }
    var isCompatible: Bool { version.isCompatibleWithCurrentDevice }

    /// Whether this build was published under the app's own identifier rather
    /// than a channel suffix of it. A beta channel is collapsed into the app
    /// (see `SourceStore.canonicalIdentifier`), which is what puts both in one
    /// list.
    var isReleaseChannel: Bool {
        let identifier = listing.app.bundleIdentifier
        return SourceStore.canonicalIdentifier(identifier) == identifier
    }

    static func == (lhs: ModBuild, rhs: ModBuild) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum ModCatalog {

    /// Every version of every listing, as a build.
    static func builds(from listings: [BrowseApp]) -> [ModBuild] {
        listings.flatMap { listing in
            listing.app.versions.map { ModBuild(listing: listing, version: $0) }
        }
    }

    /// Repository names in the order they first appear, without duplicates.
    static func repoNames(in builds: [ModBuild]) -> [String] {
        var seen: Set<String> = []
        return builds.compactMap {
            seen.insert($0.listing.sourceName).inserted ? $0.listing.sourceName : nil
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Whether `lhs` is the higher version, with the date as the tiebreak.
    ///
    /// Version numbers are compared with `.numeric` rather than as plain
    /// strings, which is the difference between 10.2 sorting above 9.8 and
    /// below it.
    static func isNewer(_ lhs: ModBuild, _ rhs: ModBuild) -> Bool {
        let order = lhs.displayVersion.compare(rhs.displayVersion, options: .numeric)
        if order != .orderedSame { return order == .orderedDescending }
        if let left = lhs.date, let right = rhs.date, left != right { return left > right }
        if lhs.date != nil && rhs.date == nil { return true }
        if lhs.date == nil && rhs.date != nil { return false }
        return false
    }

    /// The build to open on: the highest version this device can run, and a
    /// release build in preference to a pre-release one even when the
    /// pre-release is higher - which it nearly always is, since that is what a
    /// beta is for. Betas stay one tap away in the list, which is where opting
    /// into one belongs.
    static func defaultBuild(in builds: [ModBuild]) -> ModBuild? {
        let compatible = builds.filter(\.isCompatible)
        let pool = (compatible.isEmpty ? builds : compatible).sorted(by: isNewer)
        return pool.first(where: \.isReleaseChannel) ?? pool.first
    }

    /// The first line that says anything, exactly as written. Not parsed for a
    /// handle or a keyword: what a repository puts in a note is that
    /// repository's habit, so it is shown to the reader rather than read.
    static func firstLine(of note: String?) -> String? {
        note?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}
