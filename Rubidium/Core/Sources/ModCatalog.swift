//
//  ModCatalog.swift
//  Rubidium
//
//  Turns a pile of listings that share a bundle identifier into the two
//  choices a person actually makes: which mod, and which version of it.
//
//  A bundle identifier is not an app here. `com.google.ios.youtube` carries
//  well over a hundred separately-built mods in one repository, nearly all of
//  them named "YouTube", each with exactly one version. The repo format has no
//  field that says which belong together or what any of them contains.
//
//  So a mod is identified by what is *in* it. A tweak is a library injected
//  into the app, and the libraries inside an IPA are readable without
//  downloading it (see `ZipDirectory`). Two builds that carry the same extra
//  libraries are the same mod; builds that carry different ones are not;
//  and two builds with the same digest are the same file.
//
//  Nothing in this file reads a description, a note, or a publisher's handle.
//  Those are conventions of individual repositories - an earlier version of
//  this parsed "Injected with X" and "@handle |", and was silently wrong on
//  every repository that wrote its notes differently, and wrong on the one it
//  was written for wherever the note disagreed with the file.
//
//  Builds whose contents have not been read - not yet, or because the host
//  does not allow it - are grouped by their listing name alone, and are marked
//  as unread rather than presented as identified.
//

import Foundation

/// One installable build: a listing plus the specific version chosen from it.
struct ModBuild: Identifiable, Hashable {

    let listing: BrowseApp
    let version: AltAppVersion
    /// Other builds that are byte-for-byte this one, folded into it.
    var duplicateIDs: Set<String> = []

    var id: String { "\(listing.rowID.uuidString)-\(version.id)" }

    /// Whether `identifier` names this build or a copy folded into it.
    func answers(to identifier: String) -> Bool {
        id == identifier || duplicateIDs.contains(identifier)
    }

    var displayVersion: String { version.displayVersion }
    var date: Date? { version.date }

    static func == (lhs: ModBuild, rhs: ModBuild) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Every build one person published of one app in one repository.
struct ModGroup: Identifiable, Hashable {

    let repoName: String
    /// What to call this mod on screen: the identity its newest build was
    /// published under.
    ///
    /// A label, not an identity - it moves when the mod ships a build whose
    /// name spells things differently, which is exactly why `key` exists and
    /// why nothing is ever matched on this.
    let name: String
    /// Stable identity - see `ModCatalog.foldingKey`. Selection, and anything
    /// remembered between launches, keys on this.
    let key: String
    /// Newest first.
    let builds: [ModBuild]
    /// The libraries this mod adds to the app, most distinctive first. Empty
    /// when its contents have not been read.
    var tweaks: [String] = []
    /// False for a group formed from listing names alone.
    var contentsRead = false

    var id: String { "\(repoName)\u{0}\(key)" }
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

    /// A trailing version on the *mod's* own name - "Regram_1.0-b10",
    /// "Theta_1.5", "Theta_1_4" - or on the app it was built against, which
    /// some publishers stamp on with a short tag of their own:
    /// "YTMusicUltimate_v1.4.1_YTM6.03.1".
    ///
    /// That tagged form requires the number to be dotted. Without it the
    /// pattern would eat any name ending in a digit, and a mod called "Nyx 3"
    /// would lose the only thing distinguishing it from "Nyx 2".
    private static let trailingVersion =
        try! NSRegularExpression(
            pattern: "[_\\-. ](?:v?\\d+(?:[._-]\\d+)*(?:-?b\\d+)?|\\p{L}{1,4}\\d+(?:\\.\\d+)+)$",
            options: [.caseInsensitive])

    /// A trailing phrase that says which systems a build runs on rather than
    /// which mod it is: "YouTube Plus (iOS16+)", "CercubePlus (Legacy)",
    /// "YouTube Plus hỗ trợ iOS 14".
    ///
    /// Compatibility is not identity. One mod shipped three ways for three
    /// system versions is one mod, and which of the three a given device can
    /// run is already decided per build by `isCompatibleWithCurrentDevice` -
    /// so carrying it in the name splits the list into near-duplicates and
    /// tells the reader nothing the version list does not.
    ///
    /// Only a bracket that *names a system* is taken. "YouTube (YP)" and
    /// "YouTube (KC)" are different mods by different people and stay that way.
    private static let compatibilitySuffix =
        try! NSRegularExpression(
            pattern: "(?:\\s*[\\(\\[][^\\)\\]]*"
                   + "(?:ios|ipados|tvos|macos|legacy|arm64|jailbroken|jailbreak)"
                   + "[^\\)\\]]*[\\)\\]]"
                   + "|[\\s_-]+(?:for\\s+|hỗ trợ\\s+)?(?:ios|ipados)\\s*\\d+(?:\\.\\d+)*\\s*\\+?)$",
            options: [.caseInsensitive])

    /// The name with any such phrase taken off, repeatedly - a build can carry
    /// both a bracket and a trailing clause.
    static func strippingCompatibility(from name: String) -> String {
        var stem = name
        while true {
            let range = NSRange(stem.startIndex..., in: stem)
            guard let match = compatibilitySuffix.firstMatch(in: stem, range: range),
                  let matched = Range(match.range, in: stem) else { break }
            let shortened = String(stem[stem.startIndex..<matched.lowerBound])
                .trimmingCharacters(in: separators)
            // Never down to nothing: a mod genuinely called "iOS 14" would
            // otherwise lose its whole name.
            guard shortened.count >= 2 else { break }
            stem = shortened
        }
        return stem
    }

    /// The identity two builds share when they are the same mod.
    ///
    /// `strippingVersion` removes the *app's* version from a listing name and
    /// deliberately leaves the *mod's* own - a mod's version is part of what it
    /// is called. That is right for a label and wrong for an identity: it filed
    /// Regram's b7, b8 and b10 as three different mods, each reporting one
    /// version, which is the same fragmentation `strippingVersion` was written
    /// to fix, one level down.
    ///
    /// So the label keeps the version and the key drops it. Case and
    /// punctuation go too, which is what puts "Instagram (Nyx)" and
    /// "InstagramNyx" in one place.
    static func foldingKey(_ name: String) -> String {
        var stem = name
        // Twice: "Regram_1.0-b10" sheds "-b10" and then "_1.0".
        for _ in 0..<2 {
            let range = NSRange(stem.startIndex..., in: stem)
            guard let match = trailingVersion.firstMatch(in: stem, range: range),
                  let matched = Range(match.range, in: stem) else { break }
            let shortened = String(stem[stem.startIndex..<matched.lowerBound])
            guard shortened.count >= 2 else { break }
            stem = shortened
        }
        // "+" is a name character here, not punctuation: dropping it filed
        // "YouTube++" as plain "YouTube" and merged a mod into the app.
        return stem.lowercased()
            .replacingOccurrences(of: "+", with: "plus")
            .filter { $0.isLetter || $0.isNumber }
    }

    /// A library carried by at least this share of a repository's builds of an
    /// app is the app's own common ground, not what distinguishes a mod.
    private static let commonShare = 0.8

    /// How many tweak names a label spells out before counting the rest.
    private static let labelledTweaks = 3

    /// Groups listings into mods, newest build first within each.
    ///
    /// `fingerprints` is keyed by download URL. A build with one is grouped by
    /// what it contains; a build without one falls back to its listing name.
    static func groups(for listings: [BrowseApp],
                       fingerprints: [String: BuildFingerprint] = [:]) -> [ModGroup] {
        // Per repository, because "common to every build" only means something
        // among builds of the same app published together.
        var bySource: [String: [ModBuild]] = [:]
        for listing in listings {
            for version in listing.app.versions {
                bySource[listing.sourceName, default: []]
                    .append(ModBuild(listing: listing, version: version))
            }
        }

        var result: [ModGroup] = []
        for (repoName, builds) in bySource {
            result += groups(inSource: repoName, builds: builds, fingerprints: fingerprints)
        }

        // Most-built first inside a repository: a curator with forty builds
        // of an app is a more useful default than one with a single stale
        // upload. Identified mods lead; the unread follow.
        return result.sorted {
            if $0.repoName != $1.repoName {
                return $0.repoName.localizedCaseInsensitiveCompare($1.repoName) == .orderedAscending
            }
            if $0.contentsRead != $1.contentsRead { return $0.contentsRead }
            if $0.builds.count != $1.builds.count { return $0.builds.count > $1.builds.count }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func groups(inSource repoName: String,
                               builds: [ModBuild],
                               fingerprints: [String: BuildFingerprint]) -> [ModGroup] {
        var read: [(build: ModBuild, fingerprint: BuildFingerprint)] = []
        var unread: [ModBuild] = []
        for build in builds {
            if let fingerprint = fingerprints[build.version.downloadURL.absoluteString] {
                read.append((build, fingerprint))
            } else {
                unread.append(build)
            }
        }

        var groups = identifiedGroups(repoName: repoName, read: read)
        groups += unidentifiedGroups(repoName: repoName, unread: unread)
        return groups
    }

    /// Builds grouped by the libraries they add.
    private static func identifiedGroups(repoName: String,
                                         read: [(build: ModBuild, fingerprint: BuildFingerprint)]) -> [ModGroup] {
        guard !read.isEmpty else { return [] }

        var frequency: [String: Int] = [:]
        for item in read {
            for library in item.fingerprint.libraries { frequency[library, default: 0] += 1 }
        }

        // With fewer than three builds there is no "common" to speak of: two
        // builds sharing a library is as likely to be the mod as the app.
        let common: Set<String> = read.count >= 3
            ? Set(frequency.filter { Double($0.value) / Double(read.count) >= commonShare }.keys)
            : []

        var byAdded: [[String]: [(build: ModBuild, fingerprint: BuildFingerprint)]] = [:]
        for item in read {
            let added = item.fingerprint.libraries.filter { !common.contains($0) }
            byAdded[added, default: []].append(item)
        }

        return byAdded.map { added, items in
            let ordered = items.sorted { isNewer($0.build, $1.build) }
            let builds = collapsingDuplicates(ordered.map { ($0.build, $0.fingerprint.digest) })

            // Rarest first: a library in a few builds says more about which
            // mod this is than one every mod carries.
            let tweaks = added
                .sorted { (frequency[$0] ?? 0, $0) < (frequency[$1] ?? 0, $1) }
                .map(BuildFingerprint.displayName(ofLibrary:))

            // The key is what every build in the group carries, not what it adds
            // beyond the common ground. "Common" is a share of whatever has been
            // read so far, so a key built from it would change as more builds
            // were read - and a remembered choice, stored against the key, would
            // stop finding its mod the moment a repository published one more.
            // What the group's own builds carry does not depend on anyone else.
            let carried = items
                .map { Set($0.fingerprint.libraries) }
                .reduce(into: nil as Set<String>?) { shared, libraries in
                    shared = shared.map { $0.intersection(libraries) } ?? libraries
                } ?? []

            return ModGroup(repoName: repoName,
                            name: label(for: tweaks),
                            key: "contents\u{0}" + carried.sorted().joined(separator: "|"),
                            builds: builds,
                            tweaks: tweaks,
                            contentsRead: true)
        }
    }

    /// "YTKACE, Gonerino, LowContrastMode +7".
    static func label(for tweaks: [String]) -> String {
        guard !tweaks.isEmpty else { return "Base build" }
        let shown = tweaks.prefix(labelledTweaks).joined(separator: ", ")
        let rest = tweaks.count - labelledTweaks
        return rest > 0 ? "\(shown) +\(rest)" : shown
    }

    /// Builds that are the same file become one, remembering the others so a
    /// selection or a remembered choice that named a copy still finds it.
    private static func collapsingDuplicates(_ items: [(build: ModBuild, digest: String)]) -> [ModBuild] {
        var survivors: [ModBuild] = []
        var position: [String: Int] = [:]
        for item in items {
            if let index = position[item.digest] {
                survivors[index].duplicateIDs.insert(item.build.id)
                survivors[index].duplicateIDs.formUnion(item.build.duplicateIDs)
            } else {
                position[item.digest] = survivors.count
                survivors.append(item.build)
            }
        }
        return survivors
    }

    /// The fallback for builds whose contents are unknown: the listing's own
    /// name, with the app's version taken out of it. Honest about being a
    /// guess - these groups are marked as unread.
    private static func unidentifiedGroups(repoName: String, unread: [ModBuild]) -> [ModGroup] {
        var byName: [String: (label: String, builds: [ModBuild])] = [:]
        for build in unread {
            let name = strippingCompatibility(
                from: strippingVersion(from: build.listing.app.name, version: build.version.version))
            let key = foldingKey(name)
            byName[key, default: (name, [])].builds.append(build)
        }
        return byName.map { key, entry in
            let sorted = entry.builds.sorted(by: isNewer)
            return ModGroup(repoName: repoName,
                            name: sorted.first.map {
                                strippingCompatibility(
                                    from: strippingVersion(from: $0.listing.app.name,
                                                           version: $0.version.version))
                            } ?? entry.label,
                            key: "name\u{0}" + key,
                            builds: sorted)
        }
    }

    /// The first line that says anything, exactly as written. Not parsed for a
    /// handle or a keyword: what a repository puts in a note is that
    /// repository's habit, so it is shown to the reader rather than read.
    static func firstLine(of note: String?) -> String? {
        note?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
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
