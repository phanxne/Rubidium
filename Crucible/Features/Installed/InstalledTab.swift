//
//  InstalledTab.swift
//  Crucible
//
//  Crucible's record of what it installed.
//
//  iOS gives third-party apps no way to enumerate installed applications, so
//  this is a log of handoffs, not a verified inventory. The UI states that
//  rather than implying certainty it does not have.
//

import SwiftUI

struct InstalledTab: View {

    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore

    @State private var activeJob: InstallJob?
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()
                content
            }
            .navigationTitle("Installed")
            .sheet(item: $activeJob) { job in
                InstallSheet(job: job)
            }
        }
    }

    private var filteredApps: [InstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return installed.apps }
        return installed.apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
            || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder private var content: some View {
        if installed.apps.isEmpty {
            EmptyStateView(icon: "iphone",
                           title: "Nothing installed yet",
                           message: "Apps you install through Crucible are listed here so they "
                                  + "can be re-signed before the certificate expires.")
        } else if filteredApps.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search Installed")
        } else {
            List {
                let needingResign = installed.appsNeedingResign(
                    certificates: certificates.certificates).filter { app in
                    filteredApps.contains { $0.id == app.id }
                }

                if !needingResign.isEmpty {
                    Section {
                        ForEach(needingResign) { app in
                            row(for: app)
                        }
                    } header: {
                        Text("Needs re-signing")
                    } footer: {
                        Text("These were signed with a certificate that has expired or is close "
                           + "to it. Re-sign them before it lapses, or they stop launching.")
                    }
                }

                Section {
                    ForEach(filteredApps.filter { app in
                        !needingResign.contains(where: { $0.id == app.id })
                    }) { app in
                        row(for: app)
                    }
                } header: {
                    Text("Installed")
                } footer: {
                    Text("Crucible records what it handed to iOS. It cannot see what is actually "
                       + "on your home screen, so this list can drift if you delete an app.")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search Installed")
        }
    }

    private func row(for app: InstalledApp) -> some View {
        NavigationLink {
            InstalledAppDetailView(app: app, activeJob: $activeJob)
        } label: {
            InstalledRow(app: app,
                         certificate: certificates.certificates.first { $0.id == app.certificateID },
                         hasOriginal: hasOriginal(app))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                installed.forget(app)
            } label: {
                Label("Forget", systemImage: "eye.slash")
            }
        }
    }

    private func hasOriginal(_ app: InstalledApp) -> Bool {
        guard let id = app.libraryItemID, let item = library.item(id: id) else { return false }
        return item.fileExists
    }
}

// MARK: - Row

private struct InstalledRow: View {
    let app: InstalledApp
    let certificate: StoredCertificate?
    let hasOriginal: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "app.badge.checkmark")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                Text(app.bundleIdentifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if let version = app.version { Text("v\(version)") }
                    Text(app.installedAt.formatted(date: .abbreviated, time: .omitted))
                    if !hasOriginal {
                        Text("· no original")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if let certificate {
                ExpiryBadge(status: certificate.status)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Detail

struct InstalledAppDetailView: View {

    let app: InstalledApp
    @Binding var activeJob: InstallJob?

    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var optionsStore: SigningOptionsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCertificateID: UUID?

    private var original: LibraryItem? {
        guard let id = app.libraryItemID else { return nil }
        return library.item(id: id)
    }

    private var selectedCertificate: StoredCertificate? {
        certificates.certificates.first { $0.id == selectedCertificateID }
            ?? certificates.defaultCertificate
    }

    var body: some View {
        List {
            Section("Application") {
                DetailRow(label: "Bundle ID", value: app.bundleIdentifier, monospaced: true)
                if let version = app.version {
                    DetailRow(label: "Version", value: version)
                }
                DetailRow(label: "Installed",
                          value: app.installedAt.formatted(date: .abbreviated, time: .shortened))
                if let source = app.sourceName {
                    DetailRow(label: "Source", value: source)
                }
            }

            resignSection

            Section {
                Button(role: .destructive) {
                    installed.forget(app)
                    dismiss()
                } label: {
                    Label("Forget this app", systemImage: "eye.slash")
                }
            } footer: {
                Text("Removes it from this list only. The app stays on your home screen.")
            }
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { selectedCertificateID = app.certificateID ?? certificates.defaultCertificate?.id }
    }

    @ViewBuilder private var resignSection: some View {
        Section {
            if original == nil || original?.fileExists == false {
                Label("The original IPA is no longer in the Library.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if certificates.certificates.isEmpty {
                Text("Import a certificate to re-sign.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Certificate", selection: Binding(
                    get: { selectedCertificate?.id },
                    set: { selectedCertificateID = $0 }
                )) {
                    ForEach(certificates.certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }

                Button {
                    resign()
                } label: {
                    Label("Re-sign & reinstall", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!tls.isConfigured || selectedCertificate == nil)

                if !tls.isConfigured {
                    Text("Set up the install server in Settings › Installation first.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Re-sign")
        } footer: {
            Text("Re-signs the retained original and reinstalls over the existing app. "
               + "The bundle identifier is kept the same so iOS updates it in place "
               + "rather than installing a second copy.")
        }
    }

    private func resign() {
        guard let certificate = selectedCertificate else { return }

        let context = InstallContext(tls: tls,
                                     certificates: certificates,
                                     library: library,
                                     installed: installed,
                                     tweaks: tweaks)

        // Re-signing reuses whatever the app was signed with, so a tweaked
        // install stays tweaked when its certificate is renewed.
        let options = optionsStore.options(forBundleIdentifier: app.bundleIdentifier)

        Task { @MainActor in
            let job = await installer.resign(app,
                                             certificate: certificate,
                                             options: options,
                                             context: context)
            activeJob = job
        }
    }
}
