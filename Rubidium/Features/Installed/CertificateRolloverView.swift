//
//  CertificateRolloverView.swift
//  Rubidium
//
//  Re-signs everything after a certificate is replaced.
//
//  This is the one job a sideloading app is really for. A free certificate
//  lasts a week; when it lapses, every app installed with it stops launching,
//  and the fix is to sign each retained original again with the new one and
//  install it over the top. Doing that by hand is a dozen trips through the
//  Library, which is why people give up and reinstall from scratch instead.
//
//  Everything needed was already recorded: `InstalledApp.libraryItemID` points
//  at the unsigned original, and signing options are stored per bundle
//  identifier precisely so they survive an app being deleted and downloaded
//  again. What was missing is the list and the loop.
//

import SwiftUI

struct CertificateRolloverView: View {

    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var queue: InstallQueue
    @EnvironmentObject private var tls: TLSIdentityStore

    @Environment(\.dismiss) private var dismiss

    @State private var selected: Set<UUID> = []
    @State private var selectedCertificateID: UUID?
    @State private var showingQueue = false
    @State private var didPreselect = false

    private var atRisk: [InstalledApp] {
        installed.appsNeedingResign(certificates: certificates.certificates)
    }

    private var certificate: StoredCertificate? {
        certificates.certificates.first { $0.id == selectedCertificateID }
            ?? certificates.certificates.first { $0.isDefault && !$0.status.isCritical }
            ?? certificates.certificates.first { !$0.status.isCritical }
            ?? certificates.certificates.first
    }

    var body: some View {
        List {
            certificateSection

            Section {
                ForEach(installed.apps) { app in
                    row(app)
                }
            } header: {
                HStack {
                    Text("Apps")
                    Spacer()
                    Button(selected.count == installed.apps.count ? "None" : "All") {
                        selected = selected.count == installed.apps.count
                            ? []
                            : Set(installed.apps.map(\.id))
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            } footer: {
                Text("Ticked by default are the apps on a certificate that has expired or is "
                   + "close to it. An app whose original is no longer in the Library is "
                   + "downloaded again from the repository it came from, which can be a newer "
                   + "build than the one installed - the queue says so when it is.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Re-sign Apps")
        .navigationBarTitleDisplayMode(.inline)
        .background(queueLink)
        .safeAreaInset(edge: .bottom) {
            startButton
        }
        .onAppear(perform: preselect)
    }

    /// Pre-ticks the at-risk apps, once. Doing it on every appearance would
    /// undo the user's own choices when they come back from the queue.
    private func preselect() {
        guard !didPreselect else { return }
        didPreselect = true
        selected = Set(atRisk.map(\.id))
    }

    @ViewBuilder private var certificateSection: some View {
        Section {
            if certificates.certificates.isEmpty {
                Text("Import a certificate in Settings first.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else {
                Picker("Certificate", selection: Binding(get: { certificate?.id },
                                                         set: { selectedCertificateID = $0 })) {
                    ForEach(certificates.certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }

                if let certificate, certificate.status.isCritical {
                    Label("This certificate has expired too. Signing with it will not help.",
                          systemImage: "exclamationmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                // Asked before the run rather than discovered during it. A
                // profile that covers one App ID signs every app here
                // successfully and installs none of them, and finding that out
                // one slow signature at a time is the worst version of it.
                if let certificate, let warning = coverageWarning(for: certificate) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Sign with")
        }
    }

    /// How much of the selection this certificate can actually carry.
    private func coverageWarning(for certificate: StoredCertificate) -> String? {
        let chosen = installed.apps.filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        return CertificateCoverage.of(certificate, over: chosen)
            .warning(certificateName: certificate.name)
    }

    private func row(_ app: InstalledApp) -> some View {
        Button {
            if selected.contains(app.id) {
                selected.remove(app.id)
            } else {
                selected.insert(app.id)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected.contains(app.id)
                      ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(app.id)
                                     ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.displayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle(for: app))
                        .font(.caption)
                        .foregroundStyle(atRisk.contains { $0.id == app.id }
                                         ? AnyShapeStyle(Color.orange)
                                         : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(for app: InstalledApp) -> String {
        let signedWith = certificates.certificates.first { $0.id == app.certificateID }
        let hasOriginal = app.libraryItemID
            .flatMap { library.item(id: $0) }?
            .fileExists ?? false

        var parts: [String] = []
        if let signedWith { parts.append(signedWith.name) }
        if !hasOriginal { parts.append("original missing - will re-download") }
        // Which rows the warning above is about, so a partial mismatch can be
        // acted on rather than just worried about.
        if let certificate,
           !certificate.covers(bundleIdentifier: app.bundleIdentifier) {
            parts.append("not covered by \(certificate.name)")
        }
        return parts.isEmpty ? app.bundleIdentifier : parts.joined(separator: " · ")
    }

    private var startButton: some View {
        VStack(spacing: 0) {
            SheetActionButton(title: selected.isEmpty
                                ? "Select apps to re-sign"
                                : "Re-sign \(selected.count) app\(selected.count == 1 ? "" : "s")",
                              isEnabled: !selected.isEmpty && certificate != nil && tls.isConfigured,
                              action: begin)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .background(.ultraThinMaterial)
    }

    private func begin() {
        let apps = installed.apps.filter { selected.contains($0.id) }
        queue.replace(with: apps.map { app in
            QueuedInstall(displayName: app.displayName,
                          bundleIdentifier: app.bundleIdentifier,
                          origin: .resign(app))
        })
        showingQueue = true
    }

    /// `navigationDestination` is iOS 16; this is its iOS 15 equivalent.
    private var queueLink: some View {
        NavigationLink(isActive: $showingQueue) {
            InstallQueueView(autoStart: true)
        } label: {
            EmptyView()
        }
        .opacity(0)
    }
}
