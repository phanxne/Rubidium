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

        // 1. Certificate present and loadable.
        let identity: TLSIdentity
        do {
            identity = try tls.loadIdentity()
            append(DiagnosticCheck(title: "TLS certificate",
                                   outcome: .passed(detail: identity.commonName)))
        } catch {
            append(DiagnosticCheck(
                title: "TLS certificate",
                outcome: .failed(
                    detail: error.localizedDescription,
                    advice: "Import a .p12 in Settings › Installation.")))
            appendSkipped(["Hostname", "DNS resolution", "Local server", "TLS handshake"],
                          reason: "No certificate to test.")
            return
        }

        // 2. Hostname configured.
        let hostname = tls.hostname
        guard !hostname.isEmpty else {
            append(DiagnosticCheck(
                title: "Hostname",
                outcome: .failed(detail: "No hostname configured.",
                                 advice: "Enter the domain your certificate was issued for.")))
            appendSkipped(["DNS resolution", "Local server", "TLS handshake"],
                          reason: "No hostname to test.")
            return
        }
        append(DiagnosticCheck(title: "Hostname", outcome: .passed(detail: hostname)))

        // 3. DNS must point at loopback.
        do {
            let resolution = try await DNSResolver.resolveAsync(hostname: hostname)
            if resolution.resolvesToLoopback {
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
                              + "not 127.0.0.1.",
                        advice: "Point the domain's A record at 127.0.0.1. If it already is, "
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
    private func performHandshake(hostname: String, port: UInt16) async -> DiagnosticCheck {
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
                continuation.resume(returning: .failure(LocalServerError.noPortAssigned))
                return
            }

            let parameters = NWParameters(tls: NWProtocolTLS.Options(),
                                          tcp: NWProtocolTCP.Options())
            let connection = NWConnection(host: NWEndpoint.Host(hostname),
                                          port: endpointPort,
                                          using: parameters)

            let state = HandshakeState(connection: connection, continuation: continuation)

            connection.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    state.finish(.success(()))
                case .failed(let error):
                    state.finish(.failure(error))
                case .waiting(let error):
                    // On loopback, "waiting" means it cannot make progress -
                    // treat it as failure rather than hanging until the timeout.
                    state.finish(.failure(error))
                default:
                    break
                }
            }

            connection.start(queue: .global(qos: .userInitiated))

            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                state.finish(.failure(DiagnosticError.timedOut))
            }
        }

        switch result {
        case .success:
            return DiagnosticCheck(
                title: "TLS handshake",
                outcome: .passed(detail: "\(hostname) verified against the system trust store."))
        case .failure(let error):
            return DiagnosticCheck(
                title: "TLS handshake",
                outcome: .failed(
                    detail: error.localizedDescription,
                    advice: "The certificate was rejected for this hostname. Almost always "
                          + "this means it has not been trusted on this device yet: install it "
                          + "from Settings › Installation, then switch it on under Settings › "
                          + "General › About › Certificate Trust Settings. Both steps are "
                          + "needed. If it is already on, check that the certificate covers "
                          + "\(hostname) and has not expired."))
        }
    }

    /// Guarantees the continuation is resumed exactly once across the state
    /// handler and the timeout, which race.
    private final class HandshakeState: @unchecked Sendable {
        private let lock = NSLock()
        private var isFinished = false
        private let connection: NWConnection
        private var continuation: CheckedContinuation<Result<Void, Error>, Never>?

        init(connection: NWConnection,
             continuation: CheckedContinuation<Result<Void, Error>, Never>) {
            self.connection = connection
            self.continuation = continuation
        }

        func finish(_ outcome: Result<Void, Error>) {
            lock.lock()
            guard !isFinished else { lock.unlock(); return }
            isFinished = true
            let pending = continuation
            continuation = nil
            lock.unlock()

            connection.cancel()
            pending?.resume(returning: outcome)
        }
    }

    private enum DiagnosticError: LocalizedError {
        case timedOut
        var errorDescription: String? {
            "The connection timed out. The hostname most likely does not resolve to this device."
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
