//
//  TweaksView.swift
//  Rubidium
//
//  Settings › Tweaks: the library of dylibs available for injection.
//
//  A .deb is unpacked here, at import, rather than during signing - so a package
//  that turns out to contain no dylib, or to use bzip2, says so immediately
//  instead of failing a minute into a signing run.
//

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist's UTImportedTypeDeclarations - see the comment
    /// on UTType.ipa in LibraryTab.swift for why these can't be derived from
    /// the extension at runtime.
    static let dylib = UTType("com.rubidium.dylib")!
    static let debianPackage = UTType("com.rubidium.deb")!
}

struct TweaksView: View {

    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var options: SigningOptionsStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var importing = false
    @State private var errorMessage: String?
    @State private var isImporting = false

    var body: some View {
        List {
            explanation

            if tweaks.tweaks.isEmpty {
                Section {
                    Text("No tweaks imported.")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
            } else {
                Section {
                    ForEach(tweaks.tweaks) { tweak in
                        NavigationLink {
                            TweakDetailView(tweak: tweak)
                        } label: {
                            TweakRow(tweak: tweak)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                remove(tweak)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Library")
                } footer: {
                    Text("Deleting a tweak also removes it from the signing options of every "
                       + "app that used it, so nothing signs with a tweak that is not there.")
                }
            }

            Section {
                Button {
                    importing = true
                } label: {
                    ImportLabel(title: "Import .dylib or .deb", isImporting: isImporting)
                }
                .disabled(isImporting)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("Tweaks")
        .navigationBarTitleDisplayMode(.inline)
        // SwiftUI's .fileImporter proved unreliable elsewhere in the app (see
        // DocumentPicker.swift) - a plain UIKit document picker sidesteps it,
        // and lets the type filter go back to just the real types.
        .sheet(isPresented: $importing) {
            DocumentPicker(contentTypes: [.dylib, .debianPackage],
                          allowsMultipleSelection: true,
                          tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                importFiles(urls)
            }
        }
    }

    private var explanation: some View {
        Section {
            Text("Tweaks are linked into the app's binary at sign time using zsign's own "
               + "injection, the same mechanism the desktop tool uses. Nothing here parses or "
               + "rewrites Mach-O structure.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func importFiles(_ urls: [URL]) {
        errorMessage = nil
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            for url in urls {
                do {
                    try await tweaks.importTweak(from: url)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            DocumentPicker.removeCopies(urls)
        }
    }

    private func remove(_ tweak: Tweak) {
        options.forgetTweak(id: tweak.id)
        tweaks.delete(tweak)
    }
}

/// The import button's label, which turns into a spinner while a package
/// unpacks.
struct ImportLabel: View {
    let title: String
    let isImporting: Bool

    var body: some View {
        if isImporting {
            HStack(spacing: 12) {
                ProgressView()
                Text("Importing…")
            }
        } else {
            Label(title, systemImage: "square.and.arrow.down")
        }
    }
}

// MARK: - Row

private struct TweakRow: View {
    let tweak: Tweak

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: tweak.kind == .deb ? "shippingbox.fill" : "curlybraces")
                .foregroundStyle(.tint)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("\(tweak.dylibPaths.count) dylib"
                         + (tweak.dylibPaths.count == 1 ? "" : "s"))
                    if let version = tweak.version { Text("v\(version)") }
                    Text(tweak.formattedSize)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if tweak.looksLikeElleKit {
                Text("ElleKit")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
            } else if !tweak.isPresent {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Detail

struct TweakDetailView: View {

    let tweak: Tweak

    var body: some View {
        List {
            Section("Package") {
                DetailRow(label: "Kind", value: tweak.kind == .deb ? "Debian package" : "Dylib")
                if let identifier = tweak.packageIdentifier {
                    DetailRow(label: "Identifier", value: identifier, monospaced: true)
                }
                if let version = tweak.version {
                    DetailRow(label: "Version", value: version)
                }
                DetailRow(label: "Imported",
                          value: tweak.importedAt.formatted(date: .abbreviated, time: .shortened))
                DetailRow(label: "Size", value: tweak.formattedSize)
            }

            Section {
                ForEach(tweak.dylibPaths, id: \.self) { path in
                    Text(path)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } header: {
                Text("Dylibs")
            } footer: {
                Text("All of these are injected, in this order, when the tweak is selected.")
            }

            if !tweak.filterPlistNames.isEmpty {
                Section {
                    ForEach(tweak.filterPlistNames, id: \.self) { name in
                        Text(name)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Filter plists")
                } footer: {
                    Text("These tell MobileSubstrate which processes to load the tweak into on "
                       + "a jailbroken device. They are ignored here: the dylib is linked "
                       + "directly into one app's binary, so there is nothing to filter.")
                }
            }

            if !tweak.isPresent {
                Section {
                    Label("Some of this tweak's files are missing from disk.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle(tweak.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
