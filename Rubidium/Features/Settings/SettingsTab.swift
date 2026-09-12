//
//  SettingsTab.swift
//  Rubidium
//

import SwiftUI

struct SettingsTab: View {

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var signingOptions: SigningOptionsStore

    /// Green only when something here could actually sign right now: a stored
    /// certificate that has not expired. A red seal is the honest state for an
    /// empty list, which otherwise looks identical to a working one.
    /// A settings row's label: the glyph in the app's accent, the text in the
    /// label colour.
    ///
    /// `.primary` rather than a literal white: the appearance picker still
    /// offers Light, where white text on a white row is invisible. In Dark -
    /// which is what the request was looking at - `.primary` *is* white.
    ///
    /// `.tint` rather than a hardcoded red: red is only the default accent of
    /// nine the user can pick between, and an icon that ignores that choice
    /// while every other control honours it reads as a bug.
    private func settingsLabel(_ title: String, _ symbol: String) -> some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
    }

    private var hasUsableCertificate: Bool {
        certificates.certificates.contains { status in
            if case .expired = status.status { return false }
            return true
        }
    }

    var body: some View {
        NavStack {
            List {
                Section {
                    NavigationLink {
                        CertificatesView()
                    } label: {
                        HStack {
                            Label {
                                Text("Certificates").foregroundStyle(Color.primary)
                            } icon: {
                                Image(systemName: hasUsableCertificate
                                      ? "checkmark.seal" : "xmark.seal")
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(hasUsableCertificate
                                                     ? Color.green : Color.red)
                            }
                            Spacer()
                            if let attention = certificates.certificatesNeedingAttention.first {
                                ExpiryBadge(status: attention.status)
                            } else {
                                Text("\(certificates.certificates.count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        SigningOptionsView()
                    } label: {
                        settingsLabel("Signing Options", "signature")
                    }

                    NavigationLink {
                        TweaksView()
                    } label: {
                        HStack {
                            settingsLabel("Tweaks",
                                          tweaks.tweaks.isEmpty
                                              ? "puzzlepiece.extension"
                                              : "puzzlepiece.extension.fill")
                            Spacer()
                            Text("\(tweaks.tweaks.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        InstallationSettingsView()
                    } label: {
                        settingsLabel("Installation", "arrow.down.circle")
                    }
                }

                Section {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        settingsLabel("Appearance", "paintpalette")
                    }

                    NavigationLink {
                        BehaviourView()
                    } label: {
                        settingsLabel("Behaviour", "slider.horizontal.3")
                    }

                    NavigationLink {
                        LogsView()
                    } label: {
                        settingsLabel("Signing Logs", "doc.text.magnifyingglass")
                    }

                    NavigationLink {
                        StorageView()
                    } label: {
                        HStack {
                            settingsLabel("Storage", "internaldrive")
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: library.totalBytesOnDisk,
                                                           countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        settingsLabel("About", "info.circle")
                    }

                    Link(destination: Config.repositoryURL) {
                        HStack {
                            settingsLabel("GitHub Repository",
                                          "chevron.left.forwardslash.chevron.right")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Storage

struct StorageView: View {

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var installed: InstalledStore
    @State private var confirmingClearSigned = false
    @State private var confirmingClearSpare = false

    /// Originals that have a signed copy and no installed app pointing at
    /// them - the only ones that can go without costing a future re-sign.
    private var spareOriginals: [LibraryItem] {
        library.originalsNotNeeded(by: installed.apps)
    }

    var body: some View {
        List {
            Section {
                DetailRow(label: "Originals",
                          value: ByteCountFormatter.string(
                            fromByteCount: library.unsigned.reduce(0) { $0 + $1.fileSize },
                            countStyle: .file))
                DetailRow(label: "Signed",
                          value: ByteCountFormatter.string(
                            fromByteCount: library.signed.reduce(0) { $0 + $1.fileSize },
                            countStyle: .file))
            } header: {
                Text("Usage")
            } footer: {
                Text("Unsigned originals are kept so an app can be re-signed when its "
                   + "certificate expires, without downloading it again - see Keep Originals "
                   + "for Re-signing in Behaviour. Nothing is ever deleted automatically.")
            }

            if !spareOriginals.isEmpty {
                Section {
                    Button(role: .destructive) {
                        confirmingClearSpare = true
                    } label: {
                        Label("Delete \(spareOriginals.count) spare original"
                              + "\(spareOriginals.count == 1 ? "" : "s"), "
                              + ByteCountFormatter.string(
                                  fromByteCount: spareOriginals.reduce(0) { $0 + $1.fileSize },
                                  countStyle: .file),
                              systemImage: "trash")
                    }
                } footer: {
                    Text("These have a signed copy and nothing installed still points at them, "
                       + "so deleting them costs no future re-sign. Originals belonging to "
                       + "installed apps are left alone.")
                }
            }

            if !library.signed.isEmpty {
                Section {
                    Button(role: .destructive) {
                        confirmingClearSigned = true
                    } label: {
                        Label("Delete all signed apps", systemImage: "trash")
                    }
                } footer: {
                    Text("Signed output can always be rebuilt from the originals.")
                }
            }

            Section {
                Button {
                    Task { await ImageCache.shared.clearDisk() }
                } label: {
                    Label("Clear image cache", systemImage: "photo.on.rectangle")
                }
            } footer: {
                Text("Source icons and screenshots are re-downloaded as needed.")
            }

            Section("Originals") {
                if library.unsigned.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                } else {
                    ForEach(library.unsigned) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName).lineLimit(1)
                                Text(item.createdAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.formattedSize)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                library.delete(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete all signed apps?",
                            isPresented: $confirmingClearSigned,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { library.deleteAllSigned() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete spare originals?",
                            isPresented: $confirmingClearSpare,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                for item in spareOriginals { library.delete(item) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
