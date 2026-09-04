//
//  InstallationSettingsView.swift
//  Rubidium
//
//  Sets up the local install server's TLS certificate and hostname.
//

import SwiftUI
import UniformTypeIdentifiers

struct InstallationSettingsView: View {

    @EnvironmentObject private var tls: TLSIdentityStore

    @State private var isProvisioning = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            explanation
            certificateSection

            Section {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("Run diagnostics", systemImage: "stethoscope")
                }
            } footer: {
                Text("Tests DNS, the local server and the TLS handshake separately. "
                   + "Run this before your first install - iOS reports every failure in this "
                   + "chain as the same unhelpful \"Unable to Install\" alert.")
            }
        }
        .navigationTitle("Installation")
        .navigationBarTitleDisplayMode(.inline)
        // Fetched on sight rather than behind a button: there is only one
        // possible certificate, so asking the user to ask for it is a step that
        // can only be answered one way.
        .task { await provisionIfNeeded() }
    }

    // MARK: Sections

    private var explanation: some View {
        Section {
            Text("Installing on-device uses `itms-services://`, which is handled by iOS itself "
               + "and requires HTTPS from a publicly trusted certificate. Apps cannot add roots "
               + "to the system trust store, so a self-signed certificate cannot work here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var certificateSection: some View {
        Section {
            if let commonName = tls.commonName {
                VStack(alignment: .leading, spacing: 3) {
                    Label(commonName, systemImage: "lock.shield.fill")
                        .foregroundStyle(.green)
                    Text(tls.hostname)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else if isProvisioning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Fetching certificate…")
                        .foregroundStyle(.secondary)
                }
            } else if errorMessage != nil {
                Button("Try again") {
                    Task { await provision() }
                }
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("TLS certificate")
        } footer: {
            Text("Rubidium serves installs from backloop.dev, a public certificate for a domain "
               + "whose DNS points back at this device. It is fetched automatically and renewed "
               + "before it expires - there is nothing to buy, own or configure.\n\nThis is "
               + "unrelated to the signing certificate in Settings › Certificates.")
        }
    }

    // MARK: Actions

    private func provisionIfNeeded() async {
        guard tls.needsRefresh, !isProvisioning else { return }
        await provision()
    }

    private func provision() async {
        isProvisioning = true
        errorMessage = nil
        do {
            try await tls.adoptSharedCertificate()
        } catch {
            errorMessage = error.localizedDescription
        }
        isProvisioning = false
    }
}

// MARK: - Diagnostics

struct DiagnosticsView: View {

    @EnvironmentObject private var tls: TLSIdentityStore
    @StateObject private var diagnostics = DiagnosticsHolder()

    var body: some View {
        List {
            if let runner = diagnostics.runner {
                if runner.checks.isEmpty && !runner.isRunning {
                    Section {
                        Text("Runs five checks against the install path and reports which link "
                           + "in the chain is broken.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(runner.checks) { check in
                        Section {
                            DiagnosticRow(check: check)
                        }
                    }
                }

                Section {
                    Button {
                        Task { await runner.run() }
                    } label: {
                        HStack {
                            Label(runner.checks.isEmpty ? "Run diagnostics" : "Run again",
                                  systemImage: "play.circle")
                            Spacer()
                            if runner.isRunning { ProgressView() }
                        }
                    }
                    .disabled(runner.isRunning)
                } footer: {
                    if !runner.isRunning && !runner.checks.isEmpty {
                        Text(runner.hasFailures
                             ? "Fix the failures above before attempting an install."
                             : "Everything checks out. Installs should work.")
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { diagnostics.prepare(tls: tls) }
    }
}

/// Holds the diagnostics object, which needs the TLS store that is only
/// available from the environment.
@MainActor
private final class DiagnosticsHolder: ObservableObject {
    @Published private(set) var runner: InstallDiagnostics?

    func prepare(tls: TLSIdentityStore) {
        guard runner == nil else { return }
        runner = InstallDiagnostics(tls: tls)
    }
}

private struct DiagnosticRow: View {
    let check: DiagnosticCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(color)
                Text(check.title)
                    .font(.subheadline.weight(.medium))
            }

            switch check.outcome {
            case .passed(let detail):
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

            case .failed(let detail, let advice):
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Text(advice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .skipped(let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private var symbol: String {
        switch check.outcome {
        case .passed:  return "checkmark.circle.fill"
        case .failed:  return "xmark.octagon.fill"
        case .skipped: return "minus.circle"
        }
    }

    private var color: Color {
        switch check.outcome {
        case .passed:  return .green
        case .failed:  return .red
        case .skipped: return .secondary
        }
    }
}
