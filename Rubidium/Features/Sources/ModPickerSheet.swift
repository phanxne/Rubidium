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
    @Environment(\.dismiss) private var dismiss

    @State private var groups: [ModGroup] = []
    @State private var repoName = ""
    @State private var modName = ""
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
        currentGroups.first { $0.name == modName }
    }

    private var pickerList: some View {
        List {
            NavigationLink {
                SelectionListView(title: "Source",
                                  options: sourceOptions,
                                  selection: repoName,
                                  searchPrompt: "Source") { name in
                    repoName = name
                    selectFirstMod()
                }
            } label: {
                pickerRow(label: "Source", value: repoName)
            }

            NavigationLink {
                SelectionListView(title: "Modification",
                                  options: modOptions,
                                  selection: modName,
                                  searchPrompt: "Mod") { name in
                    modName = name
                    build = currentGroup?.latest
                }
            } label: {
                pickerRow(label: "Modification", value: modName)
            }

            NavigationLink {
                SelectionListView(title: "Version",
                                  options: versionOptions,
                                  selection: build?.id,
                                  searchPrompt: "Version") { id in
                    build = currentGroup?.builds.first { $0.id == id }
                }
            } label: {
                pickerRow(label: "Version",
                          value: build?.displayVersion ?? "-")
            }
        }
        .listStyle(.insetGrouped)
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
            SelectionOption(id: group.name,
                            name: group.name,
                            iconURL: group.latest?.listing.app.iconURL)
        }
    }

    private var versionOptions: [SelectionOption] {
        (currentGroup?.builds ?? []).map { build in
            SelectionOption(id: build.id,
                            name: build.displayVersion,
                            detail: build.version.isCompatibleWithCurrentDevice
                                ? nil : "Not compatible",
                            detailIsWarning: true,
                            iconURL: build.listing.app.iconURL,
                            info: build.version.localizedDescription)
        }
    }

    private func pickerRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: Get

    private var getButton: some View {
        Button {
            if let build {
                onGet(build.listing, build.version)
                dismiss()
            }
        } label: {
            Text("Get")
                .font(.system(size: 17, weight: .bold))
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

        // Open on the listing the user tapped, so the sheet confirms the choice
        // they already made rather than silently substituting another build.
        if let preferred, groups.contains(where: { $0.repoName == preferred.sourceName }) {
            repoName = preferred.sourceName
        } else {
            repoName = groups.first?.repoName ?? ""
        }

        let preferredName = preferred.flatMap { listing in
            currentGroups.first {
                $0.builds.contains { $0.listing.rowID == listing.rowID }
            }?.name
        }
        modName = preferredName ?? currentGroups.first?.name ?? ""
        build = currentGroup?.builds.first { $0.version.isCompatibleWithCurrentDevice }
             ?? currentGroup?.latest
    }

    private func selectFirstMod() {
        modName = currentGroups.first?.name ?? ""
        build = currentGroup?.latest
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
                }
                .buttonStyle(.plain)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
