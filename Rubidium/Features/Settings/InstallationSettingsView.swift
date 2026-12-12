//
//  InstallationSettingsView.swift
//  Rubidium
//
//  Sets up the local install server's TLS certificate.
//

import SwiftUI
import UniformTypeIdentifiers

struct InstallationSettingsView: View {

    @EnvironmentObject private var tls: TLSIdentityStore

    @State private var isProvisioning = false
    @State private var errorMessage: String?
    @State private var profileFile: ProfileFile?
    @AppStorage(InstallMethod.defaultsKey) private var methodRaw = InstallMethod.fullyLocal.rawValue
    @AppStorage(InstallMethod.loopbackKey) private var usesLoopback = false
    @AppStorage(InstallMethod.manifestEndpointKey) private var manifestEndpoint = ""

    private var method: InstallMethod { InstallMethod(rawValue: methodRaw) ?? .fullyLocal }

    var body: some View {
        List {
            methodSection
            if method == .semiLocal { endpointSection }
            explanation
            certificateSection
            // Only when the handshake has actually been tried and refused.
            // See `TLSIdentityStore.trustState`.
            if method == .fullyLocal, tls.trustState.isUntrusted { trustSection }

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
        // can only be answered one way. The handshake follows it, because
        // whether the trust steps below are needed is a fact about this device
        // that only a real connection can establish - and because a screen that
        // says "ready" without having tried is what sent somebody chasing a
        // signing bug for a day.
        .task {
            await provisionIfNeeded()
            await tls.verifyTrust()
        }
        // The check answers for the host an install would use, which these two
        // choices change - so what it says has to be asked again when they do.
        .onChange(of: methodRaw) { _ in Task { await tls.verifyTrust() } }
    }

    // MARK: Sections

    private var methodSection: some View {
        Section {
            Picker("Install Method", selection: $methodRaw) {
                ForEach(InstallMethod.allCases) { Text($0.title).tag($0.rawValue) }
            }
            // Fully Local never serves from 127.0.0.1: it uses this device's own
            // name, which the system installer accepts, and which needs no working
            // loopback route.
            Toggle("Use 127.0.0.1", isOn: $usesLoopback)
                .disabled(method == .fullyLocal)
        } footer: {
            switch method {
            case .fullyLocal:
                Text("Serves the install entirely from this device over HTTPS, with a "
                   + "certificate this device made for itself. Nothing leaves the device and no "
                   + "outside server is involved. You trust that certificate once, below.\n\n"
                   + "It is served from this device's own name on the local network, so Wi-Fi is "
                   + "needed. Use 127.0.0.1 applies to Semi Local only.")
            case .semiLocal:
                Text("Serves only the app from this device, over plain HTTP, and has the "
                   + "endpoint below build the install manifest that points at it. iOS trusts "
                   + "that site's own certificate, so there is nothing on this phone to trust - "
                   + "and its install prompt names the endpoint's host.\n\n"
                   + "Use 127.0.0.1 if the device's own network address does not reach it, "
                   + "which a VPN can cause.")
            }
        }
    }

    /// Semi Local has no default endpoint: nothing contacts a third party until
    /// one is chosen here.
    private var endpointSection: some View {
        Section {
            TextField("Manifest endpoint", text: $manifestEndpoint,
                      prompt: Text(verbatim: "https://…/genPlist"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Manifest endpoint")
        } footer: {
            if manifestEndpoint.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Semi Local cannot install until this is set. It must be an HTTPS address. "
                   + "Tools/manifest-endpoint in the Rubidium repository is a complete one you can "
                   + "deploy yourself.")
            } else if InstallMethod.endpoint(from: manifestEndpoint) == nil {
                Text("This is not an HTTPS address, which iOS requires for the manifest.")
                    .foregroundStyle(.red)
            } else {
                Text("It is sent the app's bundle identifier, name and version, and this "
                   + "device's address. The app itself never leaves the device.")
            }
        }
    }

    private var explanation: some View {
        Section {
            // One literal per branch: a ternary, or literals joined with +,
            // hand Text a plain String, which skips Markdown and showed the
            // backticks.
            Group {
                if method == .semiLocal {
                    Text("""
                        Installing on-device uses `itms-services://`, which is handled by iOS \
                        itself and needs a manifest from an HTTPS site it trusts. In Semi Local \
                        mode that is your manifest endpoint, so the certificate below is not used.
                        """)
                } else {
                    Text("""
                        Installing on-device uses `itms-services://`, which is handled by iOS \
                        itself and requires HTTPS from a certificate this device trusts. Rubidium \
                        makes its own for localhost, which you trust once. Nothing leaves the device.
                        """)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    /// The one-time trust install, shown when the handshake has been tried and
    /// refused.
    ///
    /// Worth spelling out rather than hiding behind a single button: a profile
    /// installed from Files lands on the device switched off, and the second
    /// step - the one under Certificate Trust Settings - is the one people miss
    /// and then spend an evening debugging, because iOS reports the resulting
    /// failure as the same "Unable to Install" alert as everything else.
    private var trustSection: some View {
        Section {
            Button {
                do {
                    profileFile = ProfileFile(url: try tls.trustProfileFile())
                } catch {
                    errorMessage = error.localizedDescription
                }
            } label: {
                Label("Save trust profile", systemImage: "arrow.down.circle.fill")
            }

            VStack(alignment: .leading, spacing: 6) {
                step(1, "Tap Save trust profile and choose Save to Files.")
                step(2, "Open the file in Files. Settings › Profile Downloaded › Install.")
                step(3, "Settings › General › About › Certificate Trust Settings, "
                      + "and switch on Rubidium Local Install.")
            }
            .padding(.vertical, 2)
        } header: {
            Text("Trust on this device")
        } footer: {
            Text("The certificate Rubidium serves installs with was made on this device, "
               + "so nothing else trusts it until you say so. It is only ever used for "
               + "localhost.\n\nRun the diagnostics below afterwards - the handshake check "
               + "is what actually proves it worked.")
        }
        .sheet(item: $profileFile) { file in
            ShareSheet(items: [file.url])
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(AnyShapeStyle(.tint)))
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var certificateSection: some View {
        Section {
            if let commonName = tls.commonName {
                VStack(alignment: .leading, spacing: 3) {
                    Label(commonName, systemImage: trustIcon)
                        .foregroundStyle(trustColour)
                    Text(identifier: tls.hostname)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(certificateSource)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(trustSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if isProvisioning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Creating certificate…")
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
            Text("Made on this device and renewed before it expires - there is nothing to "
               + "buy, own or point at anything.\n\nThis is unrelated to the signing "
               + "certificate in Settings › Certificates.")
        }
    }

    private var certificateSource: String {
        "Issued by this device's own authority, \(LocalCA.rootName)."
    }

    /// What the handshake found, in one line. This is the screen's real
    /// answer: everything above it describes what was downloaded, and only
    /// this says whether iOS will talk to it.
    private var trustSummary: String {
        switch tls.trustState {
        case .unknown:    return "Not checked yet."
        case .checking:   return "Checking this device trusts it…"
        case .trusted:    return "Trusted on this device - installs need no further setup."
        case .untrusted:  return "Not trusted on this device yet. Installs will fail silently "
                               + "until the steps below are done."
        case .inconclusive(let reason):
            return "Could not check: \(reason) That says nothing about the certificate."
        }
    }

    private var trustIcon: String {
        switch tls.trustState {
        case .trusted:   return "lock.shield.fill"
        case .untrusted: return "exclamationmark.shield.fill"
        default:         return "shield"
        }
    }

    private var trustColour: Color {
        switch tls.trustState {
        case .trusted:   return .green
        case .untrusted: return .orange
        default:         return .secondary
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
            try await tls.adoptLocalCertificate()
        } catch {
            errorMessage = error.localizedDescription
        }
        isProvisioning = false
    }
}

/// A file handed to the share sheet. `Identifiable` so a sheet can present it.
private struct ProfileFile: Identifiable {
    let url: URL
    var id: URL { url }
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
                    .foregroundStyle(.secondary)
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
