//
//  InstallationSettingsView.swift
//  Crucible
//
//  Sets up the local install server's TLS certificate and hostname.
//

import SwiftUI
import UniformTypeIdentifiers

struct InstallationSettingsView: View {

    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var pickingBundle = false
    @State private var pendingBundleURL: URL?
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var confirmingRemoval = false
    @State private var isProvisioning = false

    var body: some View {
        List {
            explanation
            certificateSection
            hostnameSection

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

            setupGuide
        }
        .navigationTitle("Installation")
        .navigationBarTitleDisplayMode(.inline)
        // SwiftUI's .fileImporter proved unreliable here (see
        // DocumentPicker.swift) - a plain UIKit document picker sidesteps it,
        // and lets the type filter go back to just the real type.
        .sheet(isPresented: $pickingBundle) {
            DocumentPicker(contentTypes: [.pkcs12],
                          tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                pendingBundleURL = urls.first
                password = ""
                errorMessage = nil
            }
        }
        .alert("Certificate password",
               isPresented: Binding(get: { pendingBundleURL != nil },
                                    set: { if !$0 { pendingBundleURL = nil } })) {
            SecureField("Password", text: $password)
            Button("Import") { performImport() }
            Button("Cancel", role: .cancel) { pendingBundleURL = nil }
        } message: {
            Text("Enter the export password for this .p12.")
        }
        .confirmationDialog("Remove the TLS certificate?",
                            isPresented: $confirmingRemoval,
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { tls.removeBundle() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Installing will stop working until another certificate is imported.")
        }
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
                    if let importedAt = tls.importedAt {
                        Text("Imported \(importedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button("Replace certificate") { pickingBundle = true }

                Button(role: .destructive) { confirmingRemoval = true } label: {
                    Text("Remove certificate")
                }
            } else {
                Button(action: provisionShared) {
                    HStack {
                        Label("Set up automatically", systemImage: "wand.and.stars")
                        if isProvisioning {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isProvisioning)

                Button {
                    pickingBundle = true
                } label: {
                    Label("Import .p12 instead", systemImage: "square.and.arrow.down")
                }
                .disabled(isProvisioning)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("TLS certificate")
        } footer: {
            if tls.commonName == nil {
                Text("Set up automatically uses backloop.dev, a public certificate for a "
                   + "domain that resolves to this device. Nothing to buy, nothing to "
                   + "configure.\n\nOr import a .p12 for a domain you own. Either way, this "
                   + "is unrelated to the signing certificate in Settings › Certificates.")
            } else if tls.isShared {
                Text("Using the shared backloop.dev certificate. It is renewed automatically "
                   + "before each install.\n\nThis is unrelated to the signing certificate in "
                   + "Settings › Certificates.")
            } else {
                Text("A .p12 containing the certificate, its private key and any intermediates. "
                   + "This is unrelated to the signing certificate in Settings › Certificates.")
            }
        }
    }

    private func provisionShared() {
        isProvisioning = true
        errorMessage = nil

        Task {
            do {
                try await tls.adoptSharedCertificate()
            } catch {
                errorMessage = error.localizedDescription
            }
            isProvisioning = false
        }
    }

    private var hostnameSection: some View {
        Section {
            TextField("install.example.com", text: $tls.hostname)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.callout.monospaced())
        } header: {
            Text("Hostname")
        } footer: {
            Text("The domain the certificate was issued for. Its public DNS A record must point "
               + "to 127.0.0.1 so iOS connects back to this device. A wildcard certificate needs "
               + "a concrete subdomain here.")
        }
    }

    private var setupGuide: some View {
        Section {
            DisclosureGroup("How to set this up") {
                VStack(alignment: .leading, spacing: 12) {
                    step(1, "Point a domain you control at loopback",
                         "Create an A record for a subdomain, for example "
                       + "install.example.com, with the value 127.0.0.1.")

                    step(2, "Get a real certificate for it",
                         "Any publicly trusted CA works. With certbot, a DNS-01 challenge "
                       + "issues a certificate for a domain that does not resolve publicly "
                       + "to a reachable server.")

                    step(3, "Bundle it as a .p12",
                         "openssl pkcs12 -export -out server.p12 \\\n"
                       + "  -inkey privkey.pem -in fullchain.pem")

                    step(4, "Import it here",
                         "Put server.p12 in Files, import it above, then run diagnostics.")

                    Text("Certificates from public CAs expire every 90 days or so. When yours "
                       + "does, installs stop working and diagnostics will say why - re-export "
                       + "and import the new bundle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .padding(.vertical, 6)
            }
            .font(.subheadline)
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(number). \(title)")
                .font(.caption.weight(.semibold))
            Text(detail)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private func performImport() {
        guard let url = pendingBundleURL else { return }
        defer { pendingBundleURL = nil }

        do {
            try tls.importBundle(from: url, password: password)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        password = ""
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
