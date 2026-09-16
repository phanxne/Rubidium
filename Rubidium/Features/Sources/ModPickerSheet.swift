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

    @State private var groups: [ModGroup] = []
    @State private var repoName = ""
    /// `ModGroup.key`, not its display name: two mods can print the same
    /// label, and a mod's label moves when its newest build spells itself
    /// differently.
    @State private var modKey = ""
    @State private var build: ModBuild?

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                pickerList
                getButton
            }
            .navigationTitle("Configuration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Ink, not accent: the accent is red, and a sheet whose
                    // whole job is a three-step choice reads as a warning when
                    // its only coloured text is a red Cancel. The Get pill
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

    private var currentGroups: [ModGroup] {
        groups.filter { $0.repoName == repoName }
    }

    private var currentGroup: ModGroup? {
        currentGroups.first { $0.key == modKey }
    }

    /// The three choices, in one glass card.
    ///
    /// Not a `List`. An inset-grouped list paints two opaque backgrounds - one
    /// for the list, one for each row - and on a glass sheet that reads as a
    /// grey slab dropped onto clear glass. It also brings a scroll view that
    /// three rows never need, which on a sheet is worse than useless: a drag
    /// on it resizes the sheet.
    private var pickerList: some View {
        VStack(spacing: 0) {
            NavigationLink {
                SelectionListView(title: "Source",
                                  options: sourceOptions,
                                  selection: repoName) { name in
                    repoName = name
                    selectFirstMod()
                }
            } label: {
                pickerRow(label: "Source", value: repoName)
            }
            .buttonStyle(.plain)

            rowDivider

            NavigationLink {
                SelectionListView(title: "Modification",
                                  options: modOptions,
                                  selection: modKey) { key in
                    modKey = key
                    build = currentGroup?.defaultBuild
                }
            } label: {
                pickerRow(label: "Modification", value: currentGroup?.name ?? "-")
            }
            .buttonStyle(.plain)

            rowDivider

            NavigationLink {
                SelectionListView(title: "Version",
                                  options: versionOptions,
                                  selection: build?.id,
                                  showsIcons: false,
                                  sorts: versionSorts) { id in
                    build = currentGroup?.builds.first { $0.id == id }
                }
            } label: {
                pickerRow(label: "Version",
                          value: build?.displayVersion ?? "-")
            }
            .buttonStyle(.plain)
        }
        .glassBackground(cornerRadius: 16)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Hairline, inset to the text rather than run edge to edge - a full-width
    /// rule inside a rounded card cuts the card in half.
    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, 16)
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
            SelectionOption(id: group.key,
                            name: group.name,
                            iconURL: group.latest?.listing.app.iconURL)
        }
    }

    /// No artwork here: every one of these is the same app, so an icon column
    /// would be one picture repeated the length of the list.
    private var versionOptions: [SelectionOption] {
        (currentGroup?.builds ?? []).map { build in
            SelectionOption(id: build.id,
                            name: build.displayVersion,
                            detail: build.version.isCompatibleWithCurrentDevice
                                ? nil : "Not compatible",
                            detailIsWarning: true,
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

    private func pickerRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .font(.body)
        .padding(.horizontal, 16)
        .frame(height: 50)
        .contentShape(Rectangle())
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
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(build == nil
                                           ? AnyShapeStyle(Color.gray)
                                           : AnyShapeStyle(.tint)))
        }
        .buttonStyle(.plain)
        .disabled(build == nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Loading

    private func load() {
        guard groups.isEmpty else { return }
        groups = ModCatalog.groups(for: sources.builds(forBundleIdentifier: bundleIdentifier))

        // What they picked last time wins, where that mod still exists. The
        // sheet still opens and the choice is still theirs to change - this
        // only decides what it opens on, and the last answer to this exact
        // question is a better guess than the row they happened to tap.
        if let remembered = installChoices.choice(forBundleIdentifier: bundleIdentifier),
           let build = remembered.resolve(in: groups) {
            repoName = remembered.sourceName
            modKey = remembered.modKey
            self.build = build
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
    }

    private func selectFirstMod() {
        modKey = currentGroups.first?.key ?? ""
        build = currentGroup?.defaultBuild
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
