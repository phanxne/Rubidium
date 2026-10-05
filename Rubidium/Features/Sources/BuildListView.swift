//
//  BuildListView.swift
//  Rubidium
//
//  Every build of an app in one source, under the version it is a build of.
//
//  This replaces a two-step choice - which mod, then which version of it - with
//  one list. The two-step version leaned on the grouping being right: if two
//  mods were folded together, or one was split in two, the person could not see
//  it, only get the wrong build. Here nothing is hidden behind a grouping. A
//  version is a fact every repository publishes, and what is under it is every
//  build that claims it, each labelled with what is known about it.
//
//  It also reads better on both shapes of repository. Where one app has a
//  hundred builds of a few dozen versions, each version has a handful under it;
//  where every build is its own version, the headers are simply the versions.
//

import SwiftUI

/// One build, with what the list needs to show and to select it.
struct BuildChoice: Identifiable {

    let build: ModBuild
    /// The key of the mod group this build sits in - what the sheet remembers.
    let modKey: String
    /// What identifies this build among its siblings: the libraries it adds
    /// where its contents were read, otherwise the first line of its note as
    /// the publisher wrote it.
    let label: String
    let detail: String
    let isCompatible: Bool
    let info: String?

    var id: String { build.id }
    var version: String { build.displayVersion }
}

struct BuildListView: View {

    let choices: [BuildChoice]
    let selection: String?
    let onSelect: (BuildChoice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var order = Order.versionDescending
    @State private var showingInfo: ReleaseNotes?
    /// The rows as they were when this list opened. Builds are still being read
    /// while somebody scrolls, and every one that lands can relabel rows - a
    /// live list reorders under the finger.
    @State private var frozen: [BuildChoice]?

    private var current: [BuildChoice] { frozen ?? choices }

    enum Order: String, CaseIterable, Identifiable {
        case versionDescending = "Version: High to Low"
        case versionAscending = "Version: Low to High"
        case newest = "Date: Newest First"
        case oldest = "Date: Oldest First"
        var id: String { rawValue }
    }

    private struct VersionSection: Identifiable {
        let version: String
        let builds: [BuildChoice]
        var id: String { version }
        var newest: Date? { builds.compactMap { $0.build.date }.max() }
    }

    private var sections: [VersionSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = trimmed.isEmpty
            ? current
            : current.filter {
                $0.version.localizedCaseInsensitiveContains(trimmed)
                    || $0.label.localizedCaseInsensitiveContains(trimmed)
            }

        let grouped = Dictionary(grouping: matching, by: \.version).map { version, builds in
            VersionSection(version: version, builds: builds.sorted(by: Self.newerFirst))
        }

        return grouped.sorted { lhs, rhs in
            switch order {
            case .versionDescending:
                return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
            case .versionAscending:
                return lhs.version.compare(rhs.version, options: .numeric) == .orderedAscending
            case .newest:
                return Self.date(lhs.newest, isAfter: rhs.newest)
            case .oldest:
                return Self.date(rhs.newest, isAfter: lhs.newest)
            }
        }
    }

    /// Undated sorts to the end either way, rather than pretending to be the
    /// oldest.
    private static func date(_ lhs: Date?, isAfter rhs: Date?) -> Bool {
        guard let lhs else { return false }
        guard let rhs else { return true }
        return lhs > rhs
    }

    private static func newerFirst(_ lhs: BuildChoice, _ rhs: BuildChoice) -> Bool {
        if lhs.build.date != rhs.build.date { return date(lhs.build.date, isAfter: rhs.build.date) }
        return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
    }

    var body: some View {
        List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.builds) { choice in
                        SelectionRow(option: SelectionOption(id: choice.id,
                                                             name: choice.label,
                                                             detail: choice.detail,
                                                             detailIsWarning: !choice.isCompatible,
                                                             info: choice.info),
                                     isSelected: choice.id == selection,
                                     showsIcon: false,
                                     onSelect: {
                                         onSelect(choice)
                                         dismiss()
                                     },
                                     onInfo: choice.info.map { notes in
                                         { showingInfo = ReleaseNotes(title: choice.label, body: notes) }
                                     })
                    }
                } header: {
                    Text(section.builds.count > 1
                         ? "\(section.version) · \(section.builds.count) builds"
                         : section.version)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hiddenScrollIndicators()
        .onAppear { if frozen == nil { frozen = choices } }
        .navigationTitle("Build")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: $order) {
                        ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .tint(.primary)
                .accessibilityLabel("Sort")
            }
        }
        .systemSearch(text: $query)
        .sheet(item: $showingInfo) { notes in
            ReleaseNotesSheet(notes: notes)
        }
    }
}
