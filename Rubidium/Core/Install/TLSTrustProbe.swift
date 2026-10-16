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
        /// The connection never got a usable path and never failed outright; the
        /// system's own reason for it.
        case noPath(String)

        var errorDescription: String? {
            switch self {
            case .badPort:
                return "The local server reported a port that cannot be connected to."
            case .timedOut:
                return "The connection timed out. The hostname most likely does not resolve "
                     + "to this device."
            case .noPath(let reason):
                return "The connection could not be made: \(reason)"
            }
        }
    }

    /// Whether an error means this device refused the certificate, as opposed to
    /// the check being unable to connect at all.
    ///
    /// The two look alike from outside and mean opposite things. A rejected
    /// certificate is a definite answer - the install will be dropped - and
    /// is worth stopping for. "Network is down" or a timeout is no answer at
    /// all: it says nothing about the certificate, and acting on it as though it
    /// did blocked installs that had nothing wrong with them and sent people to
    /// reinstall a certificate that was fine.
    static func isTrustFailure(_ error: Error) -> Bool {
        if case .tls = error as? NWError { return true }
        return false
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
                case .waiting(let error) where TLSTrustProbe.isTrustFailure(error):
                    // A refused certificate arrives here too, not as `.failed`, and it
                    // is the opposite of the case below: nothing about the network is
                    // pending, the handshake got an answer and the answer was no. It
                    // never fixes itself, so waiting out the timeout for it would only
                    // report "could not connect" about a connection that was made.
                    state.finish(.failure(error))
                case .waiting(let error):
                    // Not a failure. `.waiting` is the connection saying it has
                    // no usable path *yet* and is retrying by itself, and iOS
                    // reports transient conditions there - "Network is down"
                    // (error 50) was seen on a device, immediately after which
                    // a connection to its own loopback server would have been
                    // fine. This used to fail on the first one, which aborted
                    // installs that would have worked. It is remembered, so a
                    // path that never arrives is still reported with its reason.
                    state.noteWaiting(error)
                default:
                    break
                }
            }

            connection.start(queue: .global(qos: .userInitiated))

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish(.failure(state.waitingReason.map(ProbeError.noPath)
                                      ?? ProbeError.timedOut))
            }
        }
    }

    /// Guarantees the continuation is resumed exactly once across the state
    /// handler and the timeout, which race.
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var isFinished = false
        private var lastWaiting: String?
        private let connection: NWConnection
        private var continuation: CheckedContinuation<Result<Void, Error>, Never>?

        init(connection: NWConnection,
             continuation: CheckedContinuation<Result<Void, Error>, Never>) {
            self.connection = connection
            self.continuation = continuation
        }

        func noteWaiting(_ error: Error) {
            lock.lock()
            lastWaiting = error.localizedDescription
            lock.unlock()
        }

        var waitingReason: String? {
            lock.lock(); defer { lock.unlock() }
            return lastWaiting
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
