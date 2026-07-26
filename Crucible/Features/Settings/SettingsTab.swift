//
//  SettingsTab.swift
//  Crucible
//

import SwiftUI

struct SettingsTab: View {

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var signingOptions: SigningOptionsStore

    /// The first couple of non-default options, so the row says something
    /// useful without opening the screen.
    private var defaultsSummary: String {
        let active = signingOptions.defaults.activeSummary
        guard !active.isEmpty else { return "Default" }
        return active.count <= 2
            ? active.joined(separator: ", ")
            : "\(active[0]), \(active[1]) +\(active.count - 2)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        CertificatesView()
                    } label: {
                        HStack {
                            Label("Certificates", systemImage: "checkmark.seal")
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
                        HStack {
                            Label("Signing Options", systemImage: "slider.horizontal.3")
                            Spacer()
                            Text(defaultsSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    NavigationLink {
                        TweaksView()
                    } label: {
                        HStack {
                            Label("Tweaks", systemImage: "puzzlepiece.extension")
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
                        HStack {
                            Label("Installation", systemImage: "arrow.down.app")
                            Spacer()
                            if tls.isConfigured {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                            } else {
                                Text("Not set up")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        Label("Appearance", systemImage: "paintpalette")
                    }

                    NavigationLink {
                        AppIconView()
                    } label: {
                        Label("App Icon", systemImage: "app.dashed")
                    }

                    NavigationLink {
                        LogsView()
                    } label: {
                        Label("Signing Logs", systemImage: "doc.text.magnifyingglass")
                    }

                    NavigationLink {
                        StorageView()
                    } label: {
                        HStack {
                            Label("Storage", systemImage: "internaldrive")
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
                        Label("About", systemImage: "info.circle")
                    }

                    Link(destination: Config.repositoryURL) {
                        HStack {
                            Label("GitHub Repository", systemImage: "chevron.left.forwardslash.chevron.right")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Storage

struct StorageView: View {

    @EnvironmentObject private var library: LibraryStore
    @State private var confirmingClearSigned = false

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
                   + "certificate expires, without downloading it again. Nothing is ever "
                   + "deleted automatically.")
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
                Text("Repository icons and screenshots are re-downloaded as needed.")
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
    }
}
