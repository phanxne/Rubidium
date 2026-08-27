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
    @EnvironmentObject private var radioactive: RadioactiveStore

    /// Green only when something here could actually sign right now: a stored
    /// certificate that has not expired. A red seal is the honest state for an
    /// empty list, which otherwise looks identical to a working one.
    private var hasUsableCertificate: Bool {
        certificates.certificates.contains { status in
            if case .expired = status.status { return false }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        CertificatesView()
                    } label: {
                        HStack {
                            Label("Certificates",
                                  systemImage: hasUsableCertificate ? "checkmark.seal" : "xmark.seal")
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(hasUsableCertificate ? Color.green : Color.red)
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
                        Label("Signing Options", systemImage: "signature")
                            .foregroundStyle(Color.primary)
                    }

                    NavigationLink {
                        TweaksView()
                    } label: {
                        HStack {
                            Label("Tweaks",
                                  systemImage: tweaks.tweaks.isEmpty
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
                        Label("Installation", systemImage: "arrow.down.circle")
                            .foregroundStyle(Color.primary)
                    }
                }

                Section {
                    NavigationLink {
                        RadioactiveFeaturesView()
                    } label: {
                        HStack {
                            Label {
                                Text("Radioactive Features")
                                    .foregroundStyle(Color.primary)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Color.yellow)
                            }
                            Spacer()
                            if radioactive.activeCount > 0 {
                                Text("\(radioactive.activeCount)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Ways to make signing deliberately worse. All off by default.")
                }

                Section {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        Label("Appearance", systemImage: "paintpalette")
                            .symbolRenderingMode(.multicolor)
                    }

                    NavigationLink {
                        AppIconView()
                    } label: {
                        Label("App Icon", systemImage: "app.dashed")
                            .foregroundStyle(AppIconOption.current.tint)
                    }

                    NavigationLink {
                        LogsView()
                    } label: {
                        Label("Signing Logs", systemImage: "doc.text.magnifyingglass")
                            .foregroundStyle(Color.primary)
                    }

                    NavigationLink {
                        StorageView()
                    } label: {
                        HStack {
                            Label("Storage", systemImage: "internaldrive")
                                .foregroundStyle(Color.primary)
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
                            .foregroundStyle(Color.primary)
                    }

                    Link(destination: Config.repositoryURL) {
                        HStack {
                            Label("GitHub Repository",
                                  systemImage: "chevron.left.forwardslash.chevron.right")
                                .foregroundStyle(Color.primary)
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
