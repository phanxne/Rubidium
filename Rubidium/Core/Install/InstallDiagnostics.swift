//
//  InstallDiagnostics.swift
//  Rubidium
//
//  Proves the OTA path works before an install is attempted.
//
//  Every failure mode here surfaces to the user as the same generic
//  "Unable to Install" alert from iOS, with no indication of which link in the
//  chain broke. Testing each link separately is the difference between a
//  fixable problem and an inscrutable one.
//
//  The last check is the important one: a real TLS handshake against our own
//  listener, using the configured hostname and the system trust store. That is
//  exactly what iOS's installer does, so passing it means the certificate,
//  chain, hostname match and expiry are all genuinely acceptable - none of
//  which can be established by inspecting the certificate from inside the app.
//

import Foundation
import Network

struct DiagnosticCheck: Identifiable {
    enum Outcome {
        case passed(detail: String)
        case failed(detail: String, advice: String)
        case skipped(reason: String)
    }

    let id = UUID()
    let title: String
    let outcome: Outcome

    var isFailure: Bool {
        if case .failed = outcome { return true }
        return false
    }
}

@MainActor
final class InstallDiagnostics: ObservableObject {

    @Published private(set) var checks: [DiagnosticCheck] = []
    @Published private(set) var isRunning = false

    private let tls: TLSIdentityStore

    init(tls: TLSIdentityStore) {
        self.tls = tls
    }

    var hasFailures: Bool { checks.contains(where: \.isFailure) }

    func run() async {
        isRunning = true
        checks = []
        defer { isRunning = false }

        // 0. Can this device reach its own loopback at all, and by which route?
        // Every loopback-based install mode depends on it, and it is tested
        // first because the rest of this run cannot pass if it fails.
        // Off the main actor: it opens sockets and waits on them, and nothing
        // here may be able to freeze the screen it reports on.
        let probeHost = tls.hostname
        _ = await Task.detached {
            await LoopbackProbe.run(hostname: probeHost) { step in
                // Each step is shown the moment it finishes, in order.
                DispatchQueue.main.async { [weak self] in
                    self?.append(DiagnosticCheck(
                        title: step.title,
                        outcome: step.passed
                            ? .passed(detail: step.detail)
                            : .failed(detail: step.detail,
                                      advice: "Loopback-based installs need this to connect.")))
                }
            }
        }.value
        // Let the last queued step land before the rest of the run adds its own.
        await MainActor.run {}

        // 1. Certificate present and loadable.
        let hostname = await LocalAddress.chooseFullyLocalHost().host
        let identity: TLSIdentity
        do {
            identity = try await tls.identity(forHost: hostname)
            append(DiagnosticCheck(title: "TLS certificate",
                                   outcome: .passed(detail: identity.commonName)))
        } catch {
            append(DiagnosticCheck(
                title: "TLS certificate",
                outcome: .failed(
                    detail: error.localizedDescription,
                    advice: "The on-device certificate could not be created or read. Check that the device is unlocked and try again.")))
            appendSkipped(["Hostname", "DNS resolution", "Local server", "TLS handshake"],
                          reason: "No certificate to test.")
            return
        }

        // 2. Hostname configured.
        guard !hostname.isEmpty else {
            append(DiagnosticCheck(
                title: "Hostname",
                outcome: .failed(detail: "No hostname configured.",
                                 advice: "Connect to a network, or the install server cannot name this device.")))
            appendSkipped(["DNS resolution", "Local server", "TLS handshake"],
                          reason: "No hostname to test.")
            return
        }
        append(DiagnosticCheck(title: "Hostname", outcome: .passed(detail: hostname)))

        // 3. A name must point at loopback. An address needs no lookup.
        if hostname.contains(".") && hostname.allSatisfy({ $0.isNumber || $0 == "." }) {
            append(DiagnosticCheck(title: "DNS resolution",
                                   outcome: .passed(detail: "\(hostname) is an address - no lookup needed.")))
        } else { do {
            let resolution = try await DNSResolver.resolveAsync(hostname: hostname)
            // A `.local` name resolves to this device's network address, never to
            // loopback, so that is what counts as correct for it. Only other names
            // (localhost) have to land on loopback.
            let isLocalName = hostname.lowercased().hasSuffix(".local")
            let networkAddress = isLocalName ? LocalAddress.networkAddress() : nil
            let resolvesHere = isLocalName
                ? networkAddress.map { resolution.addresses.contains($0) } ?? false
                : resolution.resolvesToLoopback
            if resolvesHere {
                append(DiagnosticCheck(
                    title: "DNS resolution",
                    outcome: .passed(
                        detail: "\(hostname) → \(resolution.addresses.joined(separator: ", "))")))
            } else {
                append(DiagnosticCheck(
                    title: "DNS resolution",
                    outcome: .failed(
                        detail: "\(hostname) resolves to "
                              + "\(resolution.nonLoopbackAddresses.joined(separator: ", ")), "
                              + (isLocalName ? "not this device (\(networkAddress ?? "no network address"))."
                                             : "not 127.0.0.1."),
                        advice: isLocalName
                            ? "The device's .local name is not answering with its own address. "
                              + "Check that Wi-Fi is connected and that the network allows mDNS."
                            : "Point the domain's A record at 127.0.0.1. If it already is, "
                              + "your router or DNS provider is rewriting the answer - that is "
                              + "DNS rebinding protection, and it has to be disabled or worked "
                              + "around before the install path can work.")))
            }
        } catch {
            append(DiagnosticCheck(
                title: "DNS resolution",
                outcome: .failed(
                    detail: error.localizedDescription,
                    advice: "Check the domain exists and the device has a working network "
                          + "connection. Resolution goes through the system resolver, so DNS "
                          + "must be reachable even though the address itself is local.")))
        }
        }

        // 4 & 5. Start the listener and connect to it exactly as iOS would.
        let server = LocalHTTPSServer()
        defer { server.stop() }

        let probeURL = URL(string: "https://\(hostname)/none.ipa")
            ?? URL(string: "https://localhost/none.ipa")!
        let manifest = ManifestBuilder.make(bundleIdentifier: "com.rubidium.diagnostic",
                                            bundleVersion: "1.0",
                                            title: "Diagnostic",
                                            ipaURL: probeURL) ?? Data()

        let payload = ServedPayload(manifest: manifest,
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "none.ipa")

        let port: UInt16
        do {
            port = try await server.start(identity: identity, payload: payload)
            append(DiagnosticCheck(title: "Local server",
                                   outcome: .passed(detail: "Listening on 127.0.0.1:\(port)")))
        } catch {
            append(DiagnosticCheck(
                title: "Local server",
                outcome: .failed(detail: error.localizedDescription,
                                 advice: "Restart Rubidium and try again.")))
            appendSkipped(["TLS handshake"], reason: "The server did not start.")
            return
        }

        append(await performHandshake(hostname: hostname, port: port))
    }

    // MARK: - Handshake

    /// Connects to the listener through the configured hostname using default
    /// system verification. Success proves the entire chain.
    ///
    /// The connection itself lives in `TLSTrustProbe`, because the install path
    /// needs to ask the same question before it hands off - and an answer that
    /// only this screen can produce is one most people will never see.
    private func performHandshake(hostname: String, port: UInt16) async -> DiagnosticCheck {
        switch await TLSTrustProbe.verify(hostname: hostname, port: port) {
        case .success:
            return DiagnosticCheck(
                title: "TLS handshake",
                outcome: .passed(detail: "\(hostname) verified against the system trust store."))
        case .failure(let error):
            return DiagnosticCheck(
                title: "TLS handshake",
                outcome: .failed(detail: error.localizedDescription,
                                 advice: TLSTrustProbe.trustAdvice(hostname: hostname)))
        }
    }

    // MARK: - Helpers

    private func append(_ check: DiagnosticCheck) {
        checks.append(check)
    }

    private func appendSkipped(_ titles: [String], reason: String) {
        for title in titles {
            checks.append(DiagnosticCheck(title: title, outcome: .skipped(reason: reason)))
        }
    }
}
