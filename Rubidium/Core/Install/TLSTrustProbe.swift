//
//  TLSTrustProbe.swift
//  Rubidium
//
//  Asks the one question the install path cannot otherwise answer: does this
//  device trust the certificate the local server is presenting?
//
//  It matters because of the order iOS does things in. `UIApplication.open` on
//  an `itms-services://` URL hands the manifest URL to the system installer and
//  returns true as soon as iOS accepts the URL - which it does regardless of
//  what happens next. The installer then opens TLS to the hostname, and if the
//  chain does not verify it closes the connection *before sending a request*.
//  Nothing is fetched, nothing is downloaded, no prompt appears, and no error
//  comes back to us. From inside the app the two outcomes are identical.
//
//  So the app has to ask first, and the only honest way to ask is to do what
//  the installer does: connect to the same hostname on the same port with the
//  default system trust evaluation and see whether the handshake completes.
//  Inspecting the certificate from inside the process cannot answer it -
//  whether a self-signed root has been installed and switched on under
//  Certificate Trust Settings is a fact about the device, not about the
//  certificate, and there is no API that reports it.
//
//  This is cheap. The connection is to loopback, and it is torn down the moment
//  the handshake resolves either way.
//

import Foundation
import Network

enum TLSTrustProbe {

    /// How long to wait before calling a handshake that has not resolved a
    /// failure. On loopback a successful one completes in milliseconds; a
    /// connection that is still undecided after this is not going to recover.
    static let timeout: TimeInterval = 8

    enum ProbeError: LocalizedError {
        case badPort
        case timedOut

        var errorDescription: String? {
            switch self {
            case .badPort:
                return "The local server reported a port that cannot be connected to."
            case .timedOut:
                return "The connection timed out. The hostname most likely does not resolve "
                     + "to this device."
            }
        }
    }

    /// What to tell the user when the handshake is refused.
    ///
    /// One string, shared by the diagnostics screen and the install path, so
    /// the explanation does not drift between the place that tests for this and
    /// the place that hits it.
    static func trustAdvice(hostname: String) -> String {
        "This device does not trust the install certificate yet, so iOS closes the "
      + "connection before it reads anything and the install prompt never appears.\n\n"
      + "Open Settings › Installation in Rubidium and follow the three steps there: "
      + "install the certificate, then switch it on under Settings › General › About › "
      + "Certificate Trust Settings. Both are needed, and the second is the one that is "
      + "easy to miss.\n\nIf it is already switched on, check that the certificate covers "
      + "\(hostname) and has not expired."
    }

    /// Connects to `hostname:port` the way the system installer would.
    ///
    /// Uses a plain `NWProtocolTLS.Options()` on purpose: no pinning, no custom
    /// verify block, nothing that would make this succeed where the installer
    /// fails. Default system trust is the whole point of the check.
    static func verify(hostname: String,
                       port: UInt16,
                       timeout: TimeInterval = TLSTrustProbe.timeout) async -> Result<Void, Error> {

        await withCheckedContinuation { continuation in
            guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
                continuation.resume(returning: .failure(ProbeError.badPort))
                return
            }

            let connection = NWConnection(host: NWEndpoint.Host(hostname),
                                          port: endpointPort,
                                          using: NWParameters(tls: NWProtocolTLS.Options(),
                                                              tcp: NWProtocolTCP.Options()))

            let state = Completion(connection: connection, continuation: continuation)

            connection.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    state.finish(.success(()))
                case .failed(let error):
                    state.finish(.failure(error))
                case .waiting(let error):
                    // On loopback there is nothing to wait for. `.waiting`
                    // here means it cannot make progress, and treating it as
                    // pending would hang until the timeout for no gain.
                    state.finish(.failure(error))
                default:
                    break
                }
            }

            connection.start(queue: .global(qos: .userInitiated))

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish(.failure(ProbeError.timedOut))
            }
        }
    }

    /// Guarantees the continuation is resumed exactly once across the state
    /// handler and the timeout, which race.
    private final class Completion: @unchecked Sendable {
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
}
