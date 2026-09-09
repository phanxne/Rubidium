//
//  InstallQueueView.swift
//  Rubidium
//
//  The runner for a batch of installs.
//
//  It is deliberately not a progress bar you can walk away from. Downloading
//  and signing happen unattended, but every install ends at an iOS prompt on
//  the home screen, so this screen's real job is to say which app the prompt
//  that just appeared belongs to, and how many are left behind it.
//

import SwiftUI

struct InstallQueueView: View {

    /// Starts as soon as the screen appears, for the flows that already asked
    /// which apps and which certificate.
    var autoStart = false

    @EnvironmentObject private var queue: InstallQueue
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var signingOptions: SigningOptionsStore

    @Environment(\.dismiss) private var dismiss

    @State private var selectedCertificateID: UUID?

    private var certificate: StoredCertificate? {
        certificates.certificates.first { $0.id == selectedCertificateID }
            ?? certificates.certificates.first { $0.isDefault }
            ?? certificates.certificates.first
    }

    var body: some View {
        List {
            if !queue.isRunning {
                certificateSection
            }

            Section {
                ForEach(queue.entries) { entry in
                    row(entry)
                }
            } header: {
                Text(header)
            } footer: {
                Text("One at a time, on purpose: iOS installs through a prompt on your home "
                   + "screen, and only one app can be handed over at a time. Downloading and "
                   + "signing run on their own; come back when a prompt appears.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Install Queue")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if queue.isRunning {
                    Button("Stop", role: .destructive) { queue.cancel() }
                } else if queue.remaining > 0 {
                    Button("Start") { start() }
                        .disabled(certificate == nil || !tls.isConfigured)
                }
            }
        }
        .onAppear {
            if autoStart, !queue.isRunning, queue.remaining > 0 { start() }
        }
    }

    private var header: String {
        if queue.isRunning { return "Running - \(queue.remaining) left" }
        if queue.remaining == 0 && !queue.entries.isEmpty {
            return "Finished - \(queue.completed) installed, \(queue.failures.count) failed"
        }
        return "\(queue.remaining) app\(queue.remaining == 1 ? "" : "s")"
    }

    @ViewBuilder private var certificateSection: some View {
        Section {
            if certificates.certificates.isEmpty {
                Text("Import a certificate in Settings before running a queue.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else {
                Picker("Certificate", selection: Binding(get: { certificate?.id },
                                                         set: { selectedCertificateID = $0 })) {
                    ForEach(certificates.certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }
            }

            if !tls.isConfigured {
                Text("Set up the install server in Settings › Installation first.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Sign with")
        }
    }

    private func row(_ entry: QueuedInstall) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayName)
                    .font(.headline)
                    .lineLimit(1)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(isFailed(entry) ? AnyShapeStyle(Color.orange)
                                                         : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            statusGlyph(entry)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func statusGlyph(_ entry: QueuedInstall) -> some View {
        switch entry.state {
        case .waiting:
            Text("Waiting")
                .font(.caption)
                .foregroundStyle(.tertiary)
        case .downloading, .signing, .installing:
            HStack(spacing: 6) {
                ProgressView()
                Text(entry.state.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func isFailed(_ entry: QueuedInstall) -> Bool {
        if case .failed = entry.state { return true }
        return false
    }

    private func start() {
        guard let certificate else { return }
        queue.start(certificate: certificate,
                    context: QueueContext(install: InstallContext(tls: tls,
                                                                  certificates: certificates,
                                                                  library: library,
                                                                  installed: installed,
                                                                  tweaks: tweaks),
                                          installer: installer,
                                          downloader: downloader,
                                          sources: sources,
                                          options: signingOptions))
    }
}
