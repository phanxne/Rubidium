//
//  AvailableBuildsView.swift
//  Rubidium
//
//  Every build of one app the added repositories carry, grouped by version.
//
//  Deliberately not called "Version History", and deliberately not Apple's.
//  Apple's real version history is not obtainable: the App Store's web page
//  server-renders only the current version's notes, and the full list its own
//  client shows comes from an endpoint behind a token that rotates. What this
//  shows is the modding scene's history of the app instead, which is the thing
//  that is actually installable from here.
//
//  It is also where the "there are hundreds of versions" intuition finally
//  becomes true. Each individual listing carries exactly one version, so the
//  detail page above can only ever show one - but a bundle identifier is
//  routinely carried by hundreds of separately-curated listings, and across
//  them Instagram alone spans 272 distinct versions running back years.
//

import SwiftUI

struct AvailableBuildsView: View {

    let bundleIdentifier: String
    let title: String

    @EnvironmentObject private var sources: SourceStore

    /// One version, and every build of it.
    private struct VersionGroup: Identifiable {
        let version: String
        let date: Date?
        /// The fullest note any of these builds carries - most say something
        /// like "Injected with Premium", a few say nothing at all.
        let note: String?
        let builds: [BrowseApp]
        var id: String { version }
    }

    private var groups: [VersionGroup] {
        var byVersion: [String: [BrowseApp]] = [:]
        for build in sources.builds(forBundleIdentifier: bundleIdentifier) {
            guard let version = build.app.versions.first?.displayVersion else { continue }
            byVersion[version, default: []].append(build)
        }

        return byVersion.map { version, builds in
            let versions = builds.compactMap { $0.app.versions.first }
            let note = versions
                .compactMap { $0.localizedDescription }
                .filter { !$0.isEmpty }
                // The longest note is the most informative one: several
                // listings of the same version carry a bare handle while one
                // spells out what was actually injected.
                .max { $0.count < $1.count }
            return VersionGroup(version: version,
                                date: versions.compactMap(\.date).max(),
                                note: note,
                                builds: builds)
        }
        // Newest first. Repository dates are far more reliable than trying to
        // order these version strings against each other: the same identifier
        // collects builds numbered "443.0.0", "12.21" and "1.0" from
        // different modders, so a version comparison across listings is
        // comparing things that were never on the same scale.
        .sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (l?, r?): return l > r
            case (nil, _): return false
            case (_, nil): return true
            }
        }
    }

    var body: some View {
        let groups = self.groups
        List {
            Section {
                ForEach(groups) { group in
                    NavigationLink {
                        BuildsForVersionView(version: group.version, builds: group.builds)
                    } label: {
                        row(group)
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }
            } footer: {
                Text("Builds published by repositories, not Apple's version history. "
                   + "Each is a separately modified copy of the same app.")
                    .padding(.top, 8)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Available Builds")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ group: VersionGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.version)
                    .font(.headline)
                Spacer(minLength: 8)
                if let date = group.date {
                    Text(date, format: AvailableBuildsView.relativeDateStyle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let note = group.note {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Text("\(group.builds.count) build\(group.builds.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    static let relativeDateStyle: Date.RelativeFormatStyle = {
        var style = Date.RelativeFormatStyle()
        style.presentation = .numeric
        style.unitsStyle = .abbreviated
        return style
    }()
}

/// The competing builds of one version.
///
/// Ten different people publish their own "443.0.0" with different things
/// injected into it, so the choice this screen presents - whose copy - is a
/// real one. What it cannot lead with is the listing's name: all 356 Instagram
/// listings are called "Instagram", so a list titled that way is 10 identical
/// rows. The publisher's handle is the thing that actually varies, and it is
/// only ever found inside the free-text note, so it gets promoted out of it.
private struct BuildsForVersionView: View {

    let version: String
    let builds: [BrowseApp]

    var body: some View {
        List(builds) { build in
            let note = build.app.versions.first?.localizedDescription
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.publisher(from: note) ?? build.app.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let unlock = ModUnlock.detect(in: build.app) {
                                Label(unlock.rawValue, systemImage: unlock.symbolName)
                                    .labelStyle(.titleAndIcon)
                            }
                            if let size = build.app.versions.first?.formattedSize {
                                Text(size)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    AppGetButton(browseApp: build, compact: true)
                }

                // Suppressed when the note is nothing but the handle already
                // shown above it, which is what most of these listings carry.
                if let note, !note.isEmpty,
                   note.trimmingCharacters(in: .whitespacesAndNewlines)
                       != Self.publisher(from: note) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 4)
        }
        .listStyle(.plain)
        .navigationTitle("Version \(version)")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The handle a build was published under, where the note carries one -
    /// "@ipavault | Builds of Instagram…" and "@compiledipas | RyukGram…" are
    /// the shapes these actually take. Nil when the note is a description
    /// rather than a signature, in which case the caller falls back to the
    /// listing name.
    static func publisher(from note: String?) -> String? {
        guard let note else { return nil }
        let head = note
            .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard head.hasPrefix("@"), head.count <= 40 else { return nil }
        return head
    }
}
