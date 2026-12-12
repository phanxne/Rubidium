//
//  SettingsTab.swift
//  Rubidium
//

import SwiftUI

struct SettingsTab: View {

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var sources: SourceStore
    @AppStorage(InstallMethod.defaultsKey) private var methodRaw = InstallMethod.fullyLocal.rawValue
    @AppStorage(InstallMethod.manifestEndpointKey) private var manifestEndpoint = ""
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var signingOptions: SigningOptionsStore

    /// A settings row's label, in the form Settings itself uses: a white glyph
    /// on a rounded colour tile, with the title beside it in the label colour.
    private func settingsLabel(_ title: String, _ symbol: String, _ tile: Color) -> some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            SettingsIconTile(symbol: symbol, tile: tile)
        }
    }

    /// Green only when something here could actually sign right now: a stored
    /// certificate that has not expired. A red seal is the honest state for an
    /// empty list, which otherwise looks identical to a working one.
    private var hasUsableCertificate: Bool { certificates.hasUsableCertificate }

    /// The setup list stays here while anything on it is left to do.
    private var setupIsIncomplete: Bool {
        SetupState(sources: sources, certificates: certificates, tls: tls,
                   method: InstallMethod(rawValue: methodRaw) ?? .fullyLocal,
                   endpoint: manifestEndpoint)
            .nextStep != nil
    }

    var body: some View {
        NavStack {
            List {
                if setupIsIncomplete {
                    Section {
                        NavigationLink {
                            GetStartedView()
                        } label: {
                            settingsLabel("Get Started", "checklist", .blue)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        CertificatesView()
                    } label: {
                        HStack {
                            settingsLabel("Certificates",
                                          hasUsableCertificate ? "checkmark.seal.fill"
                                                               : "xmark.seal.fill",
                                          hasUsableCertificate ? .green : .red)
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
                        settingsLabel("Signing Options", "signature", .blue)
                    }

                    NavigationLink {
                        TweaksView()
                    } label: {
                        HStack {
                            settingsLabel("Tweaks", "puzzlepiece.extension.fill", .purple)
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
                        settingsLabel("Installation", "arrow.down.circle.fill", .green)
                    }
                }

                Section {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        settingsLabel("Appearance", "paintpalette.fill", .indigo)
                    }

                    NavigationLink {
                        FilterPresetsView()
                    } label: {
                        settingsLabel("Filters", "line.3.horizontal.decrease.circle.fill", .orange)
                    }

                    NavigationLink {
                        DiscoverCategoriesView()
                    } label: {
                        settingsLabel("Discover Categories", "square.grid.2x2.fill", .teal)
                    }

                    NavigationLink {
                        BehaviourView()
                    } label: {
                        settingsLabel("Behaviour", "slider.horizontal.3", .gray)
                    }

                    NavigationLink {
                        LogsView()
                    } label: {
                        settingsLabel("Signing Logs", "doc.text.magnifyingglass", .orange)
                    }

                    NavigationLink {
                        StorageView()
                    } label: {
                        HStack {
                            settingsLabel("Storage", "internaldrive.fill", .gray)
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
                        settingsLabel("About", "info.circle.fill", .gray)
                    }

                    Link(destination: Config.repositoryURL) {
                        HStack {
                            settingsLabel("GitHub Repository",
                                          "chevron.left.forwardslash.chevron.right", .black)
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

// MARK: - Icon tile

/// The rounded colour square behind a Settings row's glyph.
///
/// 29pt with a 6.5pt continuous corner is the size and shape Settings uses. The
/// side grows with Dynamic Type through `ScaledMetric`, so the tile keeps its
/// proportion to the text beside it instead of being a fixed 29pt box around a
/// glyph that has scaled away from it.
struct SettingsIconTile: View {

    let symbol: String
    let tile: Color

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

    var body: some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tile, in: RoundedRectangle(cornerRadius: side * 0.225,
                                                            style: .continuous))
            .accessibilityHidden(true)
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
