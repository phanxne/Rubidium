//
//  ModPickerSheet.swift
//  Rubidium
//
//  The pull-up behind every Get button.
//
//  One bundle identifier is routinely dozens of distinct mods across several
//  repositories, not one canonical build, so Get cannot simply download the row
//  the user happened to be looking at. This makes the choice explicit -
//  source, then mod, then version - and each of those lists carries its own
//  search, because a source with four hundred builds of Instagram is a list
//  nobody scrolls.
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
    @ObservedObject private var inspector = BuildInspector.shared

    /// Every listing of this app, kept so the groups can be rebuilt as the
    /// contents of builds are read.
    @State private var listings: [BrowseApp] = []
    @State private var groups: [ModGroup] = []
    @State private var repoName = ""
    /// `ModGroup.key`, not its display name: two mods can print the same
    /// label, and a mod's label moves when its newest build spells itself
    /// differently.
    @State private var modKey = ""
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
                            selectFirstMod()
                            startReading()
                        }
                    } label: {
                        PickerRowLabel(title: "Source", value: repoName)
                    }

                    NavigationLink {
                        SelectionListView(title: "Modification",
                                          options: modOptions,
                                          selection: modKey) { key in
                            modKey = key
                            build = currentGroup?.defaultBuild
                        }
                    } label: {
                        PickerRowLabel(title: "Modification",
                                       value: currentGroup?.name ?? "-")
                    }

                    NavigationLink {
                        SelectionListView(title: "Version",
                                          options: versionOptions,
                                          selection: build?.id,
                                          showsIcons: false,
                                          sorts: versionSorts) { id in
                            build = currentGroup?.builds.first { $0.id == id }
                        }
                    } label: {
                        PickerRowLabel(title: "Version",
                                       value: build?.displayVersion ?? "-")
                    }
                } footer: {
                    inspectionFooter
                }

                pausedSection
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
        // On the container, not the list: the list's own onDisappear fires
        // when a choice is pushed, which would stop the reading the moment
        // somebody opened the Source screen.
        .onDisappear { inspector.cancel() }
        .onChange(of: inspector.fingerprints) { _ in regroup() }
    }

    // MARK: Picking

    private var currentGroups: [ModGroup] {
        groups.filter { $0.repoName == repoName }
    }

    private var currentGroup: ModGroup? {
        currentGroups.first { $0.key == modKey }
    }

    // MARK: Options

    /// Icons come off the stored source, which is the only place that has them
    /// - a mod group knows its source only by name.
    private var sourceOptions: [SelectionOption] {
        let icons = Dictionary(sources.sources.map { ($0.name, $0.iconURL) },
                               uniquingKeysWith: { first, _ in first })
        return ModCatalog.repoNames(in: groups).map { name in
            SelectionOption(id: name, name: name, iconURL: icons[name] ?? nil)
        }
    }

    /// Each mod is its own listing in the source, so each one carries its own
    /// artwork - which is how a re-iconned build is told apart from the stock
    /// one, where the source bothered to publish a distinct icon.
    private var modOptions: [SelectionOption] {
        currentGroups.map { group in
            let count = group.builds.count == 1 ? "1 build" : "\(group.builds.count) builds"
            return SelectionOption(id: group.key,
                                   name: group.name,
                                   detail: group.contentsRead ? count : "\(count) · contents not read",
                                   iconURL: group.latest?.listing.app.iconURL,
                                   // The label names a few; this names them all.
                                   info: group.tweaks.isEmpty ? nil : Self.tweakList(group.tweaks))
        }
    }

    /// No artwork here: every one of these is the same app, so an icon column
    /// would be one picture repeated the length of the list.
    private var versionOptions: [SelectionOption] {
        (currentGroup?.builds ?? []).map { build in
            let compatible = build.version.isCompatibleWithCurrentDevice
            return SelectionOption(id: build.id,
                                   name: build.displayVersion,
                                   detail: facts(of: build, compatible: compatible),
                                   detailIsWarning: !compatible,
                                   info: build.version.localizedDescription)
        }
    }

    /// The orderings offered on the version list, newest build first by
    /// default.
    ///
    /// Version numbers are compared with `.numeric` rather than as plain
    /// strings, which is the difference between 10.2 sorting above 9.8 and
    /// below it.
    private var versionSorts: [SelectionSort] {
        let dates = Dictionary((currentGroup?.builds ?? []).map { ($0.id, $0.date) },
                               uniquingKeysWith: { first, _ in first })

        func byVersion(ascending: Bool) -> (SelectionOption, SelectionOption) -> Bool {
            { lhs, rhs in
                let order = lhs.name.compare(rhs.name, options: .numeric)
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
        }

        func byDate(newestFirst: Bool) -> (SelectionOption, SelectionOption) -> Bool {
            { lhs, rhs in
                // Builds the source never dated sort to the end either way,
                // rather than pretending to be the oldest ones.
                guard let left = dates[lhs.id] ?? nil else { return false }
                guard let right = dates[rhs.id] ?? nil else { return true }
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

    // MARK: Get

    private var getButton: some View {
        Button {
            if let build {
                installChoices.remember(bundleIdentifier: bundleIdentifier,
                                        sourceName: build.listing.sourceName,
                                        modKey: modKey)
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
        guard groups.isEmpty else { return }
        listings = sources.builds(forBundleIdentifier: bundleIdentifier)
        groups = ModCatalog.groups(for: listings, fingerprints: inspector.fingerprints)

        // What they picked last time wins, where that mod still exists. The
        // sheet still opens and the choice is still theirs to change - this
        // only decides what it opens on, and the last answer to this exact
        // question is a better guess than the row they happened to tap.
        if let remembered = installChoices.choice(forBundleIdentifier: bundleIdentifier),
           let build = remembered.resolve(in: groups) {
            repoName = remembered.sourceName
            modKey = remembered.modKey
            self.build = build
            startReading()
            return
        }

        // Otherwise open on the listing the user tapped, so the sheet confirms
        // the choice they already made rather than silently substituting
        // another build.
        if let preferred, groups.contains(where: { $0.repoName == preferred.sourceName }) {
            repoName = preferred.sourceName
        } else {
            repoName = groups.first?.repoName ?? ""
        }

        let preferredKey = preferred.flatMap { listing in
            currentGroups.first {
                $0.builds.contains { $0.listing.rowID == listing.rowID }
            }?.key
        }
        modKey = preferredKey ?? currentGroups.first?.key ?? ""
        build = currentGroup?.defaultBuild
        startReading()
    }

    private func selectFirstMod() {
        modKey = currentGroups.first?.key ?? ""
        build = currentGroup?.defaultBuild
    }

    // MARK: Reading builds

    /// Asks for the contents of this source's builds of the app.
    private func startReading() {
        let targets = listings
            .filter { $0.sourceName == repoName }
            .flatMap { listing in
                listing.app.versions.map {
                    BuildInspector.Target(url: $0.downloadURL, declaredSize: $0.size)
                }
            }
        inspector.inspect(targets)
    }

    /// Rebuilds the groups as contents arrive, keeping the user on the build
    /// they had selected. Grouping changes what a mod *is* under them, so the
    /// selection is followed by the build rather than by its old mod key - and
    /// by any copy folded into it, since identical uploads collapse to one.
    private func regroup() {
        let previous = build?.id
        let regrouped = ModCatalog.groups(for: listings, fingerprints: inspector.fingerprints)
        groups = regrouped

        guard let previous else { return }
        let home = regrouped.first {
            $0.repoName == repoName && $0.builds.contains { $0.answers(to: previous) }
        }
        if let home, let match = home.builds.first(where: { $0.answers(to: previous) }) {
            modKey = home.key
            build = match
        } else {
            selectFirstMod()
        }
    }

    private static func tweakList(_ tweaks: [String]) -> String {
        "Libraries these builds add to the app:\n\n"
            + tweaks.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                .map { "• \($0)" }
                .joined(separator: "\n")
    }

    /// What a person can see about a build without trusting its name: how big,
    /// how old, and whether it is one of several identical uploads.
    private func facts(of build: ModBuild, compatible: Bool) -> String {
        var parts: [String] = []
        if !compatible { parts.append("Not compatible") }
        parts.append(build.version.formattedSize)
        if let date = build.date {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        let copies = build.duplicateIDs.count
        if copies > 0 { parts.append("\(copies + 1) identical uploads") }
        return parts.joined(separator: " · ")
    }

    /// Under the three rows rather than in a row of its own, so it stays in
    /// view at the half-height detent instead of sitting beneath the Get bar.
    @ViewBuilder
    private var inspectionFooter: some View {
        switch inspector.state {
        case .reading(let done, let total):
            HStack(spacing: 8) {
                ProgressView()
                Text("Reading builds: \(done) of \(total)")
            }

        case .finished(let unreadable) where unreadable > 0:
            Text("\(unreadable) \(unreadable == 1 ? "build" : "builds") could not be read, "
               + "usually because the host does not allow partial downloads. They are grouped "
               + "by name and marked as such.")

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var pausedSection: some View {
        if case .pausedOnMeteredNetwork(let builds, let bytes) = inspector.state {
            Section {
                Button("Read \(builds) Builds") { inspector.allowMeteredNetwork() }
            } footer: {
                Text("Paused so it does not use your data plan. Reading them would transfer "
                   + "about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).")
            }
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
