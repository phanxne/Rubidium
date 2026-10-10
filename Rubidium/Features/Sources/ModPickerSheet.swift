//
//  ModPickerSheet.swift
//  Rubidium
//
//  The pull-up behind every Get button.
//
//  One bundle identifier is routinely dozens of distinct mods across several
//  repositories, not one canonical build, so Get cannot simply download the row
//  the user happened to be looking at. This makes the choice explicit - source,
//  then version, then which of that version's builds - and each of those lists
//  carries its own search, because a source with four hundred builds of
//  Instagram is a list nobody scrolls.
//
//  Built from system controls throughout - an inset-grouped `List` of
//  `NavigationLink`s over `LabeledContent`, a system prominent button, the
//  system's own sheet material - so it picks up Liquid Glass, Dynamic Type,
//  Increase Contrast and the press states from the OS rather than imitating
//  them. The pieces that need an OS newer than the iOS 15 floor fall back to
//  the closest thing that exists there.
//

import SwiftUI

struct ModPickerSheet: View {

    /// Every listing sharing this identifier is offered, not just the one the
    /// user tapped.
    let bundleIdentifier: String
    /// Where the sheet opens: the listing the Get button belonged to.
    let preferred: BrowseApp?

    let onGet: (BrowseApp, AltAppVersion) -> Void

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var installChoices: InstallChoiceStore
    @Environment(\.dismiss) private var dismiss

    @State private var allBuilds: [ModBuild] = []
    @State private var repoName = ""
    @State private var build: ModBuild?

    var body: some View {
        NavStack {
            List {
                Section {
                    NavigationLink {
                        SelectionListView(title: "Source",
                                          options: sourceOptions,
                                          selection: repoName) { name in
                            repoName = name
                            build = ModCatalog.defaultBuild(in: sourceBuilds)
                        }
                    } label: {
                        PickerRowLabel(title: "Source", value: repoName)
                    }

                    NavigationLink {
                        SelectionListView(title: "Version",
                                          options: versionOptions,
                                          selection: build?.displayVersion,
                                          showsIcons: false,
                                          sorts: versionSorts) { version in
                            build = ModCatalog.defaultBuild(
                                in: sourceBuilds.filter { $0.displayVersion == version })
                        }
                    } label: {
                        PickerRowLabel(title: "Version",
                                       value: build?.displayVersion ?? "-")
                    }

                    NavigationLink {
                        SelectionListView(title: "Builds",
                                          options: buildOptions,
                                          selection: build?.id,
                                          nameFont: .subheadline,
                                          iconSize: 40,
                                          detail: { option in
                                              guard let match = versionBuilds.first(where: { $0.id == option.id })
                                              else { return AnyView(EmptyView()) }
                                              return AnyView(BuildDetailSheet(build: match))
                                          }) { id in
                            build = versionBuilds.first { $0.id == id }
                        }
                    } label: {
                        PickerRowLabel(title: "Builds", value: buildSummary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .bottom) { getButton }
            .navigationTitle("Configuration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Ink, not accent: the accent is red, and a sheet whose
                    // whole job is a three-step choice reads as a warning when
                    // its only coloured text is a red Cancel. The Get button
                    // carries the colour here.
                    Button("Cancel") { dismiss() }
                        .tint(.primary)
                }
            }
        }
        .expandableDetents()
        .onAppear(perform: load)
    }

    // MARK: Picking

    /// Every build in the chosen source.
    private var sourceBuilds: [ModBuild] {
        allBuilds.filter { $0.listing.sourceName == repoName }
    }

    /// The chosen source's builds of the chosen version.
    private var versionBuilds: [ModBuild] {
        guard let version = build?.displayVersion else { return [] }
        return sourceBuilds.filter { $0.displayVersion == version }
    }

    // MARK: Options

    /// Icons come off the stored source, which is the only place that has them.
    private var sourceOptions: [SelectionOption] {
        let icons = Dictionary(sources.sources.map { ($0.name, $0.iconURL) },
                               uniquingKeysWith: { first, _ in first })
        return ModCatalog.repoNames(in: allBuilds).map { name in
            SelectionOption(id: name, name: name, iconURL: icons[name] ?? nil)
        }
    }

    /// One row per distinct version, with how many builds claim it.
    ///
    /// No artwork: every one of these is the same app, so an icon column would
    /// be one picture repeated the length of the list.
    private var versionOptions: [SelectionOption] {
        Dictionary(grouping: sourceBuilds, by: \.displayVersion).map { version, builds in
            let count = builds.count == 1 ? "1 build" : "\(builds.count) builds"
            let runnable = builds.contains(where: \.isCompatible)
            return SelectionOption(id: version,
                                   name: version,
                                   detail: runnable ? count : "Not compatible",
                                   detailIsWarning: !runnable)
        }
    }

    /// The orderings offered on the version list, highest first by default.
    private var versionSorts: [SelectionSort] {
        let newest = Dictionary(grouping: sourceBuilds, by: \.displayVersion)
            .mapValues { $0.compactMap(\.date).max() }

        func byVersion(ascending: Bool) -> (SelectionOption, SelectionOption) -> Bool {
            { lhs, rhs in
                let order = lhs.name.compare(rhs.name, options: .numeric)
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
        }

        func byDate(newestFirst: Bool) -> (SelectionOption, SelectionOption) -> Bool {
            { lhs, rhs in
                // Versions the source never dated sort to the end either way,
                // rather than pretending to be the oldest ones.
                guard let left = newest[lhs.id] ?? nil else { return false }
                guard let right = newest[rhs.id] ?? nil else { return true }
                return newestFirst ? left > right : left < right
            }
        }

        return [
            SelectionSort(id: "version-desc", name: "Version: High to Low",
                          areInIncreasingOrder: byVersion(ascending: false)),
            SelectionSort(id: "version-asc", name: "Version: Low to High",
                          areInIncreasingOrder: byVersion(ascending: true)),
            SelectionSort(id: "date-desc", name: "Date: Newest First",
                          areInIncreasingOrder: byDate(newestFirst: true)),
            SelectionSort(id: "date-asc", name: "Date: Oldest First",
                          areInIncreasingOrder: byDate(newestFirst: false)),
        ]
    }

    /// Every build of the chosen version, newest upload first.
    ///
    /// A build is named by its listing's name, which is frequently the thing
    /// that actually says which mod it is. Where several builds carry the same
    /// name, it tells them apart no better than a blank would, so the first
    /// line of the note goes underneath as written. That is decided from the
    /// names in front of it, not from what any repository tends to write.
    private var buildOptions: [SelectionOption] {
        let names = versionBuilds.map { $0.listing.app.name }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)

        return versionBuilds
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    guard let left = lhs.date else { return false }
                    guard let right = rhs.date else { return true }
                    return left > right
                }
                return label(of: lhs).localizedCaseInsensitiveCompare(label(of: rhs)) == .orderedAscending
            }
            .map { build in
                let shared = (counts[build.listing.app.name] ?? 0) > 1
                let app = build.listing.app
                return SelectionOption(id: build.id,
                                       name: label(of: build),
                                       // What the row does not show but a person might type:
                                       // who made it and what the publisher wrote about it.
                                       searchText: [app.developerName,
                                                    app.subtitle,
                                                    app.localizedDescription,
                                                    build.version.localizedDescription]
                                           .compactMap { $0 }
                                           .joined(separator: "\n"),
                                       caption: shared
                                           ? ModCatalog.firstLine(of: build.version.localizedDescription)
                                           : nil,
                                       // Size and date are in the detail page; the row
                                       // keeps only what would make somebody pick another.
                                       detail: build.isCompatible ? nil : "Not compatible",
                                       detailIsWarning: !build.isCompatible,
                                       // Each listing carries its own artwork, which is how a
                                       // re-iconned build is told apart from the stock one.
                                       iconURL: build.listing.app.iconURL)
            }
    }

    private func label(of build: ModBuild) -> String {
        build.listing.app.name
    }

    /// How many builds there are, or which one is chosen when there is only
    /// the choice of one.
    private var buildSummary: String {
        let count = versionBuilds.count
        guard let build else { return "-" }
        return count > 1 ? "\(count) builds" : label(of: build)
    }

    // MARK: Get

    private var getButton: some View {
        Button {
            if let build {
                installChoices.remember(bundleIdentifier: bundleIdentifier,
                                        sourceName: build.listing.sourceName)
                onGet(build.listing, build.version)
                dismiss()
            }
        } label: {
            Text("Get")
                .frame(maxWidth: .infinity)
        }
        .prominentCapsuleButton()
        .disabled(build == nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .modifier(BottomBarBackground())
    }

    // MARK: Loading

    private func load() {
        guard allBuilds.isEmpty else { return }
        allBuilds = ModCatalog.builds(from: sources.builds(forBundleIdentifier: bundleIdentifier))

        // What they picked last time wins, where that source still carries the
        // app. The sheet still opens and the choice is still theirs to change -
        // this only decides what it opens on.
        if let remembered = installChoices.choice(forBundleIdentifier: bundleIdentifier),
           allBuilds.contains(where: { $0.listing.sourceName == remembered.sourceName }) {
            repoName = remembered.sourceName
            build = ModCatalog.defaultBuild(in: sourceBuilds)
            return
        }

        // Otherwise open on the listing the user tapped, so the sheet confirms
        // the choice they already made rather than silently substituting
        // another build.
        if let preferred, allBuilds.contains(where: { $0.listing.sourceName == preferred.sourceName }) {
            repoName = preferred.sourceName
            build = sourceBuilds.filter { $0.listing.rowID == preferred.rowID }
                .sorted(by: ModCatalog.isNewer).first
                ?? ModCatalog.defaultBuild(in: sourceBuilds)
        } else {
            repoName = ModCatalog.repoNames(in: allBuilds).first ?? ""
            build = ModCatalog.defaultBuild(in: sourceBuilds)
        }
    }
}

/// One of the sheet's three choices: a name on the left, the current value on
/// the right in the secondary colour.
///
/// `LabeledContent` is exactly that and is iOS 16. Below it the same layout is
/// drawn by hand, which is the only reason this wrapper exists.
private struct PickerRowLabel: View {

    let title: String
    let value: String

    var body: some View {
        if #available(iOS 16.0, *) {
            LabeledContent(title, value: value)
        } else {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text(value)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The system bar material behind the Get button, before iOS 26.
///
/// On iOS 26 the button is Liquid Glass and floats over the list by itself;
/// earlier releases need something behind it or list rows show through.
private struct BottomBarBackground: ViewModifier {

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.background(.bar)
        }
    }
}

/// A plain search field.
///
/// Not `.searchable`: these lists live inside a half-height sheet, where the
/// system search bar collapses into the navigation bar and takes the title
/// with it. This stays where it is put.
struct SearchField: View {

    @Binding var text: String
    var prompt: String
    /// Draws as a floating capsule over the content rather than a filled
    /// rectangle sitting inside a bar of its own.
    var floating = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        // See the same control in DiscoverTab: without a
                        // frame the target is the glyph, around 17pt.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
                .buttonStyle(.plain)
            }
        }
        .font(floating ? .body : .subheadline)
        .padding(.horizontal, floating ? 16 : 10)
        .padding(.vertical, floating ? 12 : 8)
        .modifier(SearchFieldBackground(floating: floating))
    }
}

/// The two backgrounds a `SearchField` can wear.
///
/// Split out because the floating one is the system's own glass capsule, which
/// has to be applied as a whole - `glassEffect` draws the shape itself rather
/// than filling a `background`, so the two cannot share one code path.
private struct SearchFieldBackground: ViewModifier {

    let floating: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if floating {
            content.glassPill(interactive: true)
        } else {
            content
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
