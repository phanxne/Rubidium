//
//  SigningContentsViews.swift
//  Rubidium
//
//  What is inside the app, and which of it to leave behind.
//
//  Two screens over one extraction: the dylibs the executable loads, and the
//  frameworks and plug-ins sitting in the bundle. Both are marked for removal
//  the same way, and both read `IPAContentsScanner`, which unzips the archive
//  once and hands the same answer to whichever asks second.
//

import SwiftUI

/// Loads an archive's contents once and reports which state it is in.
@MainActor
final class IPAContentsLoader: ObservableObject {

    @Published private(set) var contents: IPAContents?
    @Published private(set) var errorMessage: String?

    func load(_ ipa: URL) async {
        guard contents == nil, errorMessage == nil else { return }
        do {
            contents = try await IPAContentsScanner.shared.contents(of: ipa)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A row that marks one item for removal.
private struct RemovalToggle: View {

    let title: String
    @Binding var names: [String]
    let name: String

    var body: some View {
        Toggle(isOn: Binding(
            get: { names.contains(name) },
            set: { marked in
                if marked {
                    if !names.contains(name) { names.append(name) }
                } else {
                    names.removeAll { $0 == name }
                }
            }
        )) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// While the archive is being unzipped, and when it cannot be.
private struct ContentsStatus: View {

    let loader: IPAContentsLoader

    var body: some View {
        if let message = loader.errorMessage {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Reading the archive")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Dylibs

struct SigningDylibsView: View {

    let ipa: URL
    @Binding var options: SigningOptions

    @StateObject private var loader = IPAContentsLoader()

    /// Only the ones the app brought with it. A system dylib's load command is
    /// not something anyone means to delete, and listing four hundred of them
    /// buries the handful that matter.
    private var listed: [String] {
        (loader.contents?.loadedDylibs ?? []).filter {
            $0.hasPrefix("@rpath") || $0.hasPrefix("@executable_path")
        }
    }

    private var hiddenCount: Int {
        (loader.contents?.loadedDylibs.count ?? 0) - listed.count
    }

    var body: some View {
        List {
            if loader.contents == nil {
                Section { ContentsStatus(loader: loader) }
            } else {
                Section {
                    if listed.isEmpty {
                        Text("No injected dylibs.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(listed, id: \.self) { name in
                            RemovalToggle(title: name,
                                          names: $options.removedDylibNames,
                                          name: name)
                        }
                    }
                } footer: {
                    Text("Anything switched on here has its load command removed "
                       + "while the app is signed.")
                }

                if hiddenCount > 0 {
                    Section {
                        EmptyView()
                    } header: {
                        Text("Hidden")
                    } footer: {
                        Text("\(hiddenCount) required system dylib"
                           + "\(hiddenCount == 1 ? "" : "s") not shown.")
                    }
                }
            }
        }
        .navigationTitle("Dylibs")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loader.load(ipa) }
    }
}

// MARK: - Frameworks & PlugIns

struct SigningFrameworksView: View {

    let ipa: URL
    @Binding var options: SigningOptions

    @StateObject private var loader = IPAContentsLoader()

    var body: some View {
        List {
            if let contents = loader.contents {
                if contents.frameworks.isEmpty && contents.plugIns.isEmpty {
                    Text("No Frameworks or PlugIns Found.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    if !contents.frameworks.isEmpty {
                        Section("Frameworks") {
                            ForEach(contents.frameworks) { bundle in
                                RemovalToggle(title: "Frameworks/\(bundle.name)",
                                              names: $options.removedFrameworkNames,
                                              name: bundle.name)
                            }
                        }
                    }

                    if !contents.plugIns.isEmpty {
                        Section {
                            ForEach(contents.plugIns) { bundle in
                                RemovalToggle(title: "PlugIns/\(bundle.name)",
                                              names: $options.removedPlugInNames,
                                              name: bundle.name)
                            }
                        } header: {
                            Text("PlugIns")
                        } footer: {
                            Text("An extension that needs a profile of its own is a "
                               + "common reason a sign that should work does not.")
                        }
                    }
                }
            } else {
                Section { ContentsStatus(loader: loader) }
            }
        }
        .navigationTitle("Frameworks & PlugIns")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loader.load(ipa) }
    }
}
