//
//  VariantPickerSheet.swift
//  Crucible
//
//  One bundle identifier is routinely dozens of distinct mods across
//  several repos, not one canonical build - so "Get" can't just download
//  the row you happen to be viewing. This sheet makes the choice explicit:
//  repository, then modification, then version, each narrowing the next.
//

import SwiftUI

struct VariantPickerSheet: View {

    let groups: [(repoName: String, variants: [BrowseApp])]

    @Binding var selectedRepoName: String
    @Binding var selectedModName: String
    @Binding var selectedVersion: AltAppVersion?

    let onGet: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var modsInSelectedRepo: [BrowseApp] {
        groups.first { $0.repoName == selectedRepoName }?.variants ?? []
    }

    private var selectedVariant: BrowseApp? {
        modsInSelectedRepo.first { $0.app.name == selectedModName }
    }

    private var versionsInSelectedVariant: [AltAppVersion] {
        selectedVariant?.app.versions ?? []
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    NavigationLink {
                        OptionListView(title: "Repository",
                                       options: groups.map(\.repoName),
                                       selection: selectedRepoName) { name in
                            selectedRepoName = name
                            if let first = groups.first(where: { $0.repoName == name })?.variants.first {
                                selectedModName = first.app.name
                                selectedVersion = first.app.latestCompatibleVersion ?? first.app.versions.first
                            }
                        }
                    } label: {
                        pickerRow(label: "Repository", value: selectedRepoName)
                    }

                    NavigationLink {
                        OptionListView(title: "Modifications",
                                       options: modsInSelectedRepo.map(\.app.name),
                                       selection: selectedModName) { name in
                            selectedModName = name
                            if let variant = modsInSelectedRepo.first(where: { $0.app.name == name }) {
                                selectedVersion = variant.app.latestCompatibleVersion ?? variant.app.versions.first
                            }
                        }
                    } label: {
                        pickerRow(label: "Modifications", value: selectedModName)
                    }

                    NavigationLink {
                        VersionListView(versions: versionsInSelectedVariant, selection: $selectedVersion)
                    } label: {
                        pickerRow(label: "Version", value: selectedVersion?.displayVersion ?? "-")
                    }
                }
                .listStyle(.insetGrouped)

                Button {
                    onGet()
                    dismiss()
                } label: {
                    Text("Get")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Capsule().fill(selectedVersion == nil ? AnyShapeStyle(Color.gray) : AnyShapeStyle(.tint)))
                }
                .buttonStyle(.plain)
                .disabled(selectedVersion == nil)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .navigationTitle(selectedModName)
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
        .presentationDetents([.medium])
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
}

private struct OptionListView: View {
    let title: String
    let options: [String]
    let selection: String
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(options, id: \.self) { option in
            Button {
                onSelect(option)
                dismiss()
            } label: {
                HStack {
                    Text(option).foregroundStyle(.primary)
                    Spacer()
                    if option == selection {
                        Image(systemName: "checkmark").foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct VersionListView: View {
    let versions: [AltAppVersion]
    @Binding var selection: AltAppVersion?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(versions) { version in
            Button {
                selection = version
                dismiss()
            } label: {
                HStack {
                    Text(version.displayVersion).foregroundStyle(.primary)
                    Spacer()
                    if version.id == selection?.id {
                        Image(systemName: "checkmark").foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationTitle("Version")
        .navigationBarTitleDisplayMode(.inline)
    }
}
