//
//  SigningOptionsView.swift
//  Rubidium
//
//  Settings › Signing Options: the global defaults, the saved presets, and the
//  list of apps that have overridden both.
//

import SwiftUI

struct SigningOptionsView: View {

    @EnvironmentObject private var store: SigningOptionsStore

    @State private var draft = SigningOptions.default
    @State private var namingPreset = false
    @State private var presetName = ""

    var body: some View {
        Form {
            Section {
                Text("These apply to every app that has not been given its own settings. "
                   + "Changing them never affects an app that is already signed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            SigningOptionsEditor(options: $draft, showsIdentity: false)

            presetsSection
            overridesSection
        }
        .navigationTitle("Signing Options")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { EditButton() }
        }
        .onAppear { draft = store.defaults }
        // Written on every edit rather than behind a Save button: there is no
        // partially-valid state here, and a defaults screen that silently
        // discards changes on a back-swipe is worse than one that saves eagerly.
        .onChange(of: draft) { store.setDefaults($0) }
        .alert("Save preset", isPresented: $namingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") {
                store.savePreset(name: presetName, options: draft)
                presetName = ""
            }
            Button("Cancel", role: .cancel) { presetName = "" }
        } message: {
            Text("Saves the settings above under a name you can apply to any app later.")
        }
    }

    // MARK: Presets

    @ViewBuilder private var presetsSection: some View {
        Section {
            ForEach(store.presets) { preset in
                NavigationLink {
                    PresetDetailView(preset: preset)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name)
                        Text(summary(preset.options))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        store.deletePreset(preset)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }

            Button {
                namingPreset = true
            } label: {
                Label("Save current settings as a preset", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("Presets")
        } footer: {
            Text("A preset is copied when applied, not linked. Editing one later will not "
               + "change apps that were already signed with it.")
        }
    }

    // MARK: Overrides

    @ViewBuilder private var overridesSection: some View {
        if !store.overrides.isEmpty {
            Section {
                ForEach(store.overrides.keys.sorted(), id: \.self) { bundleID in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bundleID)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let options = store.overrides[bundleID] {
                            Text(summary(options))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.clearOverride(forBundleIdentifier: bundleID)
                        } label: {
                            Label("Reset", systemImage: "arrow.uturn.backward")
                        }
                    }
                }

                Button(role: .destructive) {
                    store.clearAllOverrides()
                } label: {
                    Text("Reset all overrides")
                }
            } header: {
                Text("Per-app overrides")
            } footer: {
                Text("These apps ignore the defaults above. Resetting one puts it back on the "
                   + "defaults; it does not change an app that is already installed.")
            }
        }
    }

    private func summary(_ options: SigningOptions) -> String {
        let active = options.activeSummary
        return active.isEmpty ? "Defaults" : active.joined(separator: " · ")
    }
}

// MARK: - Preset detail

struct PresetDetailView: View {

    let preset: SigningPreset

    @EnvironmentObject private var store: SigningOptionsStore
    @State private var draft = SigningOptions.default

    var body: some View {
        Form {
            SigningOptionsEditor(options: $draft, showsIdentity: false)
        }
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { EditButton() }
        }
        .onAppear { draft = preset.options }
        .onChange(of: draft) { store.updatePreset(preset, options: $0) }
    }
}

// MARK: - Per-app override

/// The override screen reached from the sign sheet.
///
/// Identity is deliberately absent: the bundle identifier is decided next to
/// the certificate that constrains it, and duplicating that here would let the
/// two disagree.
struct AppSigningOptionsView: View {

    let bundleIdentifier: String?
    let appName: String
    var appVersion: String?
    @Binding var options: SigningOptions

    @EnvironmentObject private var store: SigningOptionsStore

    var body: some View {
        Form {
            if let bundleIdentifier {
                Section {
                    Menu {
                        Button("Global defaults") { options = store.defaults }
                        ForEach(store.presets) { preset in
                            Button(preset.name) { options = preset.options }
                        }
                    } label: {
                        Label("Load from…", systemImage: "tray.and.arrow.down")
                    }

                    Button {
                        store.setOverride(options, forBundleIdentifier: bundleIdentifier)
                    } label: {
                        Label("Remember for \(appName)", systemImage: "pin")
                    }

                    if store.hasOverride(forBundleIdentifier: bundleIdentifier) {
                        Button(role: .destructive) {
                            store.clearOverride(forBundleIdentifier: bundleIdentifier)
                            options = store.defaults
                        } label: {
                            Text("Forget these settings")
                        }
                    }
                } footer: {
                    Text(store.hasOverride(forBundleIdentifier: bundleIdentifier)
                         ? "\(appName) has its own settings, saved against \(bundleIdentifier). "
                         + "They are reused every time it is signed, including re-signs."
                         : "Changes apply to this run only unless you save them.")
                }
            }

            SigningOptionsEditor(options: $options,
                                 showsIdentity: false,
                                 bundleIdentifier: bundleIdentifier,
                                 appName: appName,
                                 appVersion: appVersion)
        }
        .navigationTitle("Options")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { EditButton() }
        }
    }
}
