//
//  InjectorView.swift
//  Rubidium
//
//  The injector: what gets linked into an app before it is signed.
//
//  Every part of this already worked - `TweakStore` holds the dylibs,
//  `TweakCatalogStore` knows which ones fit which app, `TweakFetcher` pulls
//  them from GitHub, and zsign links them. What was missing was a place to do
//  it. Choosing tweaks lived four taps deep inside "All options", importing one
//  lived in Settings, and the catalog was reachable only through a single
//  all-or-nothing "Install Modified" button on an app's page. Three surfaces,
//  none of them next to the app being signed.
//
//  This is the one surface: what is being injected, in what order, what the
//  catalog offers for this app, what is already in the library, and a file
//  picker - with the two link-time switches that only mean anything once
//  something is actually being injected.
//
//  Order is not cosmetic. Dylibs are linked in the order they are listed, and a
//  tweak that hooks another has to come after it, which is why the injecting
//  list is reorderable rather than a set of checkmarks.
//

import SwiftUI
import UniformTypeIdentifiers

struct InjectorView: View {

    let bundleIdentifier: String?
    let appName: String
    let appVersion: String?
    @Binding var options: SigningOptions

    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var catalog: TweakCatalogStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var importing = false
    @State private var errorMessage: String?
    /// Catalog tweak currently being fetched, so its row can show progress and
    /// a second tap cannot start the download twice.
    @State private var fetchingDefinitionID: String?
    /// True while picked files are unpacking.
    @State private var isImportingFiles = false

    var body: some View {
        Form {
            injectingSection
            suggestedSection
            librarySection
            addSection
            if !options.injectedTweakIDs.isEmpty { linkOptionsSection }
            substrateSection
        }
        .navigationTitle("Injector")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving now would let the app be signed without the tweak that is
        // still unpacking.
        .navigationBarBackButtonHidden(isImportingFiles)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if options.injectedTweakIDs.count > 1 { EditButton() }
            }
        }
        // Cheap when the cache is warm, and without it the suggestions section
        // is empty on a fresh install for no reason the user can see.
        .task { await catalog.refreshIfStale() }
        .sheet(isPresented: $importing) {
            DocumentPicker(contentTypes: [.dylib, .debianPackage],
                           allowsMultipleSelection: true,
                           tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                importing = false
                importFiles(urls)
            }
        }
    }

    // MARK: Injecting

    /// The selected tweaks, in injection order, alongside any id that no longer
    /// resolves. A missing one is shown rather than dropped: signing refuses to
    /// run with a tweak whose file has gone (`SigningError.tweakMissing`), so
    /// quietly hiding it would leave an unexplained failure.
    private var selected: [(id: UUID, tweak: Tweak?)] {
        options.injectedTweakIDs.map { ($0, tweaks.tweak(id: $0)) }
    }

    @ViewBuilder private var injectingSection: some View {
        Section {
            if options.injectedTweakIDs.isEmpty {
                Text("Nothing is being injected. The app will be signed as it is.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(selected, id: \.id) { entry in
                    if let tweak = entry.tweak {
                        TweakLine(tweak: tweak)
                    } else {
                        Label("Missing tweak", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .onMove { source, destination in
                    options.injectedTweakIDs.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    options.injectedTweakIDs.remove(atOffsets: offsets)
                }
            }
        } header: {
            Text("Injecting into \(appName)")
        } footer: {
            if options.injectedTweakIDs.count > 1 {
                Text("Linked in this order. A tweak that hooks another has to come after it.")
            }
        }
    }

    // MARK: Suggested

    /// Catalog tweaks that fit this app and are not already selected.
    private var suggestions: [TweakDefinition] {
        guard let bundleIdentifier else { return [] }
        let alreadyIn = Set(selected.compactMap { $0.tweak?.catalogTweakID })
        return catalog
            .compatibleTweaks(forBundleIdentifier: bundleIdentifier, appVersion: appVersion)
            .filter { !alreadyIn.contains($0.id) }
    }

    @ViewBuilder private var suggestedSection: some View {
        if !suggestions.isEmpty {
            Section {
                ForEach(suggestions) { definition in
                    Button {
                        add(definition)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(definition.name)
                                    .foregroundStyle(Color.primary)
                                if let summary = definition.summary {
                                    Text(summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if definition.isExperimental == true {
                                    Text("Experimental")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer(minLength: 8)
                            if fetchingDefinitionID == definition.id {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.tint)
                            }
                        }
                        // `.plain` shrinks a button's hit area to its drawn
                        // content, which in a Form row means the gaps between
                        // the label and the row edges stop responding.
                        .contentShape(Rectangle())
                    }
                    // Plain, so only the download glyph carries the accent.
                    // A Form row wrapped in a default Button tints its whole
                    // label, which turned every tweak name red.
                    .buttonStyle(.plain)
                    .disabled(fetchingDefinitionID != nil)
                }
            } header: {
                Text("Known for this app")
            } footer: {
                Text("Downloaded from the tweak's own release page and kept in your library.")
            }
        }
    }

    // MARK: Library

    private var unselected: [Tweak] {
        tweaks.tweaks.filter { !options.injectedTweakIDs.contains($0.id) }
    }

    @ViewBuilder private var librarySection: some View {
        if !unselected.isEmpty {
            Section("Your library") {
                ForEach(unselected) { tweak in
                    Button {
                        options.injectedTweakIDs.append(tweak.id)
                    } label: {
                        HStack {
                            TweakLine(tweak: tweak)
                            Spacer(minLength: 8)
                            Image(systemName: "plus.circle")
                                .foregroundStyle(.tint)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Adds this tweak")
                }
            }
        }
    }

    // MARK: Adding a file

    private var addSection: some View {
        Section {
            Button {
                importing = true
            } label: {
                ImportLabel(title: "Add a .dylib or .deb", isImporting: isImportingFiles)
            }
            .disabled(isImportingFiles)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Text("A .deb is unpacked on import, so a package with no dylib in it says so now "
               + "rather than a minute into signing.")
        }
    }

    // MARK: Link options

    private var linkOptionsSection: some View {
        Section {
            Toggle("Link weakly", isOn: $options.injectWeakly)
            Toggle("Inject into extensions", isOn: $options.injectIntoExtensions)
        } footer: {
            Text("A weak link lets the app launch even when the dylib fails to load, instead "
               + "of crashing on start. Extensions are separate binaries and are left alone "
               + "unless asked for.")
        }
    }

    private var substrateSection: some View {
        Section {
            Toggle("Replace substrate with ElleKit", isOn: $options.replaceSubstrateWithElleKit)

            if options.replaceSubstrateWithElleKit && tweaks.elleKit == nil {
                Label("No ElleKit in your library - the swap will be skipped.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text("Tweaks built against Cydia Substrate look for a library that does not exist "
               + "on a sideloaded app. This points them at ElleKit instead.")
        }
    }

    // MARK: Actions

    private func add(_ definition: TweakDefinition) {
        fetchingDefinitionID = definition.id
        errorMessage = nil
        Task { @MainActor in
            defer { fetchingDefinitionID = nil }
            do {
                let asset = try await TweakFetcher.shared.fetch(definition)
                let tweak = try await tweaks.importCatalogAsset(from: asset.fileURL,
                                                          definitionID: definition.id,
                                                          assetID: asset.assetID,
                                                          repo: definition.repo)
                if !options.injectedTweakIDs.contains(tweak.id) {
                    // Appended rather than inserted: the catalog's own
                    // `injectOrder` only orders a whole resolved set, and the
                    // user's existing choices are not part of that set.
                    options.injectedTweakIDs.append(tweak.id)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        errorMessage = nil
        isImportingFiles = true
        Task { @MainActor in
            defer { isImportingFiles = false }
            for url in urls {
                do {
                    let tweak = try await tweaks.importTweak(from: url)
                    options.injectedTweakIDs.append(tweak.id)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            DocumentPicker.removeCopies(urls)
        }
    }
}

// MARK: - Row

private struct TweakLine: View {

    let tweak: Tweak

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tweak.kind == .deb ? "shippingbox" : "curlybraces")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("\(tweak.dylibPaths.count) dylib\(tweak.dylibPaths.count == 1 ? "" : "s")")
                    if let version = tweak.version {
                        Text("·")
                        Text(version)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if !tweak.isPresent {
                Spacer(minLength: 8)
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
        }
    }
}
