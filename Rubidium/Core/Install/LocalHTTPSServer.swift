//
//  LocalHTTPSServer.swift
//  Rubidium
//
//  Minimal HTTPS server for the OTA install handoff.
//
//  Serves exactly two things - the manifest and one IPA - to iOS's own
//  installer, which fetches them over TLS from the configured hostname. The
//  listener binds to 127.0.0.1; the hostname resolves there via public DNS, so
//  no traffic leaves the device.
//
//  Range requests are supported because the installer issues them for large
//  payloads, and files are streamed in chunks rather than buffered: a 500MB IPA
//  read into memory would be killed by jetsam.
//

import Foundation
import Network
import Security

// MARK: - Errors

enum LocalServerError: LocalizedError {
    case identityUnavailable(underlying: Error)
    case listenerFailed(underlying: Error)
    case noPortAssigned
    case notRunning
    case startTimedOut
    case manifestEndpointMissing

    var errorDescription: String? {
        switch self {
        case .manifestEndpointMissing:
            return "Semi Local needs a manifest endpoint. Add the HTTPS address of yours in "
                 + "Settings › Installation, or switch to Fully Local."
        case .identityUnavailable(let underlying):
            return "The TLS certificate could not be loaded: \(underlying.localizedDescription)"
        case .listenerFailed(let underlying):
            return "The local server could not start: \(underlying.localizedDescription)"
        case .noPortAssigned:
            return "The local server started but was not assigned a port."
        case .notRunning:
            return "The local server is not running."
        case .startTimedOut:
            return "The local server did not start in time. It may be blocked by another "
                 + "process using the port, or by a network condition on this device."
        }
    }
}

// MARK: - Payload

/// What one install serves.
struct ServedPayload {
    let manifest: Data
    let ipaURL: URL
    /// Path component for the IPA.
    let ipaName: String
    /// Path component for the manifest. Unique per install in the app, as
    /// Feather's is, so that nothing about one attempt can be mistaken for the
    /// next.
    var manifestName = "manifest.plist"
    /// Placeholder artwork the manifest points at - see `InstallIcon`.
    var displayImage = Data()
    var fullSizeImage = Data()
    /// The page Semi Local mode loads in Safari, which redirects to the install
    /// link. Empty in Fully Local mode.
    var installPage = Data()

    static let displayImageName = "app57x57.png"
    static let fullSizeImageName = "app512x512.png"

    var manifestPath: String { "/\(manifestName)" }
    var ipaPath: String { "/\(ipaName)" }
    var displayImagePath: String { "/\(Self.displayImageName)" }
    var fullSizeImagePath: String { "/\(Self.fullSizeImageName)" }
    /// Derived from the IPA name, which is a per-install UUID, so the page that
    /// carries the install link cannot be found by requesting a fixed path from
    /// another device on the network.
    var installPagePath: String {
        let stem = (ipaName as NSString).deletingPathExtension
        return "/install-\(stem)"
    }
}

// MARK: - Server

final class LocalHTTPSServer {

    /// How long `start()` waits for the listener to become `.ready` before
    /// giving up. See the `.waiting` handling in `start()`.
    private let startTimeout: TimeInterval

    /// Which port to listen on.
    enum PortChoice {
        /// A random port in the range, retrying others if one is taken. The
        /// default is 4000-8000, which is where Feather's server listens and
        /// so a range installs are known to work from; the system's own
        /// ephemeral range, which this used to use, was never tried.
        case random(ClosedRange<UInt16>)
        /// Whatever the system hands out. For tests, which must not collide
        /// with each other or with anything else on the machine.
        case anyAvailable
    }

    private let portChoice: PortChoice

    /// Both injectable so a test can watch what happens after the window closes
    /// without sitting through ten seconds of it, and can run without claiming a
    /// fixed port.
    init(startTimeout: TimeInterval = 10, ports: PortChoice = .random(4000...8000)) {
        self.startTimeout = startTimeout
        self.portChoice = ports
    }

    /// Ports to try, in order. Capped: a range with nothing free in thirty
    /// random draws has bigger problems than this can fix.
    private func candidatePorts() -> [NWEndpoint.Port] {
        switch portChoice {
        case .anyAvailable:
            return [.any]
        case .random(let range):
            return Array(range.shuffled().prefix(30)).compactMap { NWEndpoint.Port(rawValue: $0) }
        }
    }

    private let queue = DispatchQueue(label: "app.rubidium.httpserver")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let lock = NSLock()

    /// Read on the connection queue, written by the caller - always via `lock`.
    private var _payload: ServedPayload?

    private var payload: ServedPayload? {
        lock.lock(); defer { lock.unlock() }
        return _payload
    }

    /// Replaces what is served without restarting the listener.
    ///
    /// The manifest has to contain the port, and the port is not known until
    /// the listener is ready - so the payload is finalised after start rather
    /// than restarting to chase a port number.
    func updatePayload(_ payload: ServedPayload) {
        lock.lock()
        _payload = payload
        lock.unlock()
    }

    private(set) var port: UInt16?

    var isRunning: Bool { listener != nil }

    /// What iOS actually asked for while this server was up.
    ///
    /// `UIApplication.open("itms-services://…")` returning true says only that
    /// iOS accepted the URL; it says nothing about whether the installer then
    /// did anything. These counters are the first real evidence: the installer
    /// fetches the manifest, then ranges over the IPA. A handoff that ends with
    /// no manifest request did not start an install, whatever the UI said.
    struct Delivery {
        var manifestRequests = 0
        /// Loads of the Semi Local install page.
        var pageRequests = 0
        var payloadRequests = 0
        /// Connections that reached the listener at all, and how many of those
        /// finished the TLS handshake. Between "iOS never connected" and "iOS
        /// connected and walked away from the certificate" is the whole
        /// difference between two unrelated faults, and until these existed the
        /// server could not say which it was.
        var connectionsAccepted = 0
        var handshakesCompleted = 0
        /// Where connections came from, and the errors they ended with.
        var peers: [String] = []
        var connectionFailures: [String] = []
        var bytesSent: Int64 = 0
        /// Every byte of the IPA has gone out, whether in one response or several
        /// ranges. A tail read on its own (a zip directory, a resume) reaches the
        /// end of the file without having sent what comes before it, so reaching
        /// the end is not the test; covering `0..<total` is.
        var payloadCompleted = false
        /// Merged, sorted byte ranges of the IPA already sent.
        private var servedRanges: [Range<Int64>] = []

        mutating func recordServed(_ range: Range<Int64>, total: Int64) {
            guard !range.isEmpty else { return }
            var merged: [Range<Int64>] = []
            var current = range
            for existing in servedRanges {
                if existing.upperBound < current.lowerBound {
                    merged.append(existing)
                } else if current.upperBound < existing.lowerBound {
                    merged.append(current)
                    current = existing
                } else {
                    current = min(existing.lowerBound, current.lowerBound)
                        ..< max(existing.upperBound, current.upperBound)
                }
            }
            merged.append(current)
            servedRanges = merged
            if merged.count == 1, merged[0].lowerBound == 0, merged[0].upperBound >= total {
                payloadCompleted = true
            }
        }
        /// When a chunk of the IPA last went out.
        var lastByteAt: Date?

        var manifestWasFetched: Bool { manifestRequests > 0 }
        /// iOS has begun: it fetched the manifest (Fully Local) or the browser
        /// loaded the install page (Semi Local, where the manifest is not ours to
        /// serve).
        var started: Bool { manifestRequests > 0 || pageRequests > 0 || payloadRequests > 0 }
        var payloadWasRead: Bool { bytesSent > 0 }

        /// iOS is reading the IPA right now: it has asked for it, has not got all
        /// of it, and a chunk went out in the last few seconds.
        ///
        /// What separates a transfer worth protecting from a server that is only
        /// still up. A server lingers after a handoff for a slow prompt or a big
        /// file, and an install that iOS began and the person cancelled lingers
        /// just the same - and a new install must not be refused because of that.
        var isTransferring: Bool {
            guard payloadRequests > 0, !payloadCompleted, let lastByteAt else { return false }
            return Date().timeIntervalSince(lastByteAt) < 15
        }
    }

    /// Read on the main actor after the fact; written on the connection queue.
    private var _delivery = Delivery()

    /// Survives `stop()` on purpose - it is read after the server is torn down,
    /// to describe the install that just ended. `start()` resets it.
    var delivery: Delivery {
        lock.lock(); defer { lock.unlock() }
        return _delivery
    }

    private func note(_ change: (inout Delivery) -> Void) {
        lock.lock()
        change(&_delivery)
        lock.unlock()
    }

    // MARK: Lifecycle

    /// Starts the listener and returns the assigned port.
    ///
    /// With no identity the server speaks plain HTTP, which is what Semi Local
    /// mode serves: the IPA only, to an installer that was told where to find it
    /// by a manifest from somewhere else.
    func start(identity: TLSIdentity?, payload: ServedPayload) async throws -> UInt16 {
        stop()
        note { $0 = Delivery() }

        var securityIdentity: sec_identity_t?
        if let identity {
            guard let made = identity.makeSecurityIdentity() else {
                throw LocalServerError.identityUnavailable(
                    underlying: TLSIdentityError.noIdentityFound)
            }
            securityIdentity = made
        }

        // A port that is already taken fails the listener, and the next one is
        // tried. Anything else - a timeout, a missing port - is not a reason to
        // try again.
        var lastError: Error = LocalServerError.noPortAssigned
        for requested in candidatePorts() {
            do {
                return try await listen(on: requested,
                                        securityIdentity: securityIdentity,
                                        payload: payload)
            } catch let error as LocalServerError {
                guard case .listenerFailed = error else { throw error }
                lastError = error
                listener?.cancel()
                listener = nil
            }
        }
        throw lastError
    }

    private func listen(on requested: NWEndpoint.Port,
                        securityIdentity: sec_identity_t?,
                        payload: ServedPayload) async throws -> UInt16 {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true

        let parameters: NWParameters
        if let securityIdentity {
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions,
                                                    securityIdentity)
            // The installer negotiates modern TLS; there is no reason to allow less.
            sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions,
                                                              .TLSv12)
            parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcpOptions)
        }
        parameters.allowLocalEndpointReuse = true
        // Every IPv4 interface, as Feather's server is. This used to be loopback
        // only, on the principle that nothing here should be reachable off the
        // device; the installer reaches this through a hostname that resolves to
        // 127.0.0.1, so the difference is only that the server is also visible to
        // the local network for as long as an install lasts. It is the one
        // deliberate widening in matching Feather, and it was asked for.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "0.0.0.0", port: requested)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw LocalServerError.listenerFailed(underlying: error)
        }

        updatePayload(payload)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let assignedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            // `resumed` is read and written from both the listener's state
            // callback (serial on `queue`) and the timeout fallback below
            // (also scheduled on `queue`), so both land on the same serial
            // queue and never race each other - the lock is not needed for
            // exclusion so much as it is for clarity that this is guarded.
            var resumed = false
            /// Whether this call was the one that settled the start. The
            /// timeout below needs to know, because only a start that never
            /// finished is its business.
            @discardableResult
            func resumeOnce(_ result: Result<UInt16, Error>) -> Bool {
                guard !resumed else { return false }
                resumed = true
                switch result {
                case .success(let port): continuation.resume(returning: port)
                case .failure(let error): continuation.resume(throwing: error)
                }
                return true
            }

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue {
                        resumeOnce(.success(port))
                    } else {
                        resumeOnce(.failure(LocalServerError.noPortAssigned))
                    }
                case .failed(let error):
                    resumeOnce(.failure(LocalServerError.listenerFailed(underlying: error)))
                case .cancelled:
                    resumeOnce(.failure(LocalServerError.notRunning))
                case .waiting, .setup:
                    break
                @unknown default:
                    break
                }
            }
            listener.start(queue: queue)

            // `.waiting` (port exhaustion, a transient path condition) has no
            // terminal follow-up of its own to catch in the switch above, so
            // without a backstop the continuation - and the install job
            // driving it - could hang forever with no error, no failure
            // state and no way to cancel.
            //
            // Only a start that never finished is cancelled. This used to
            // cancel the listener unconditionally, so ten seconds after every
            // successful start the port stopped accepting connections. iOS
            // fetches the manifest as the install prompt appears but opens a
            // new connection for the IPA only once somebody taps Install - so
            // anybody who took longer than ten seconds over the prompt got a
            // refused connection and an install that failed after they had
            // agreed to it.
            queue.asyncAfter(deadline: .now() + startTimeout) {
                if resumeOnce(.failure(LocalServerError.startTimedOut)) {
                    listener.cancel()
                }
            }
        }

        port = assignedPort
        return assignedPort
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = nil

        lock.lock()
        _payload = nil
        let active = connections
        connections.removeAll()
        lock.unlock()

        for connection in active.values { connection.cancel() }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        lock.lock()
        connections[key] = connection
        lock.unlock()

        note {
            $0.connectionsAccepted += 1
            let peer = "\(connection.endpoint)"
            if !$0.peers.contains(peer) && $0.peers.count < 6 { $0.peers.append(peer) }
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.note { $0.handshakesCompleted += 1 }
            case .failed(let error):
                self?.note { if $0.connectionFailures.count < 6 { $0.connectionFailures.append("\(error)") } }
                self?.forget(connection)
            case .waiting(let error):
                self?.note { if $0.connectionFailures.count < 6 { $0.connectionFailures.append("waiting: \(error)") } }
            case .cancelled:
                self?.forget(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, accumulated: Data())
    }

    private func forget(_ connection: NWConnection) {
        lock.lock()
        connections[ObjectIdentifier(connection)] = nil
        lock.unlock()
    }

    /// Reads until the end of the header block. Bodies are ignored - the
    /// installer only ever issues GETs.
    private func receiveRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }

            if error != nil || (data == nil && isComplete) {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let data { buffer.append(data) }

            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 64 * 1024 {
                    // No sane request has headers this large.
                    self.send(status: 431, reason: "Request Header Fields Too Large",
                              body: Data(), contentType: "text/plain", on: connection)
                    return
                }
                self.receiveRequest(on: connection, accumulated: buffer)
                return
            }

            let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
            let request = HTTPRequest(raw: String(decoding: headerData, as: UTF8.self))
            self.handle(request, on: connection)
        }
    }

    // MARK: Routing

    private func handle(_ request: HTTPRequest?, on connection: NWConnection) {
        guard let request, let payload else {
            send(status: 400, reason: "Bad Request", body: Data(),
                 contentType: "text/plain", on: connection)
            return
        }

        guard request.method == "GET" || request.method == "HEAD" else {
            send(status: 405, reason: "Method Not Allowed", body: Data(),
                 contentType: "text/plain", on: connection)
            return
        }

        switch request.path {
        case payload.manifestPath:
            note { $0.manifestRequests += 1 }
            send(status: 200, reason: "OK",
                 body: request.method == "HEAD" ? Data() : payload.manifest,
                 contentType: "text/xml",
                 declaredLength: payload.manifest.count,
                 keepAlive: request.keepsAlive,
                 on: connection)

        case payload.installPagePath:
            // The page is only needed once, plus a retry or two if Safari reloads
            // it. Past that it is gone, so it cannot be read at leisure later in
            // the grace window.
            guard delivery.pageRequests < 3 || request.method == "HEAD" else {
                send(status: 404, reason: "Not Found", body: Data(),
                     contentType: "text/plain", on: connection)
                return
            }
            note { $0.pageRequests += 1 }
            send(status: 200, reason: "OK",
                 body: request.method == "HEAD" ? Data() : payload.installPage,
                 contentType: "text/html",
                 declaredLength: payload.installPage.count,
                 keepAlive: request.keepsAlive,
                 on: connection)

        case payload.displayImagePath:
            send(status: 200, reason: "OK",
                 body: request.method == "HEAD" ? Data() : payload.displayImage,
                 contentType: "image/png",
                 declaredLength: payload.displayImage.count,
                 keepAlive: request.keepsAlive,
                 on: connection)

        case payload.fullSizeImagePath:
            send(status: 200, reason: "OK",
                 body: request.method == "HEAD" ? Data() : payload.fullSizeImage,
                 contentType: "image/png",
                 declaredLength: payload.fullSizeImage.count,
                 keepAlive: request.keepsAlive,
                 on: connection)

        case payload.ipaPath:
            note { $0.payloadRequests += 1 }
            sendFile(at: payload.ipaURL, request: request, on: connection)

        default:
            send(status: 404, reason: "Not Found", body: Data(),
                 contentType: "text/plain", on: connection)
        }
    }

    // MARK: Responses

    private func send(status: Int,
                      reason: String,
                      body: Data,
                      contentType: String,
                      declaredLength: Int? = nil,
                      extraHeaders: [String: String] = [:],
                      keepAlive: Bool = false,
                      on connection: NWConnection) {

        var headers = [
            "Content-Type": contentType,
            "Content-Length": String(declaredLength ?? body.count),
            "Accept-Ranges": "bytes"
        ]
        // Left open when the client wants it open, as Feather's server does: an
        // HTTP/1.1 connection is persistent unless somebody says otherwise. This
        // used to close after every response, on the grounds that the installer
        // opens a new connection per range - which was never observed, and means a
        // fresh TLS handshake for every one of them.
        if !keepAlive { headers["Connection"] = "close" }
        headers.merge(extraHeaders) { _, new in new }

        var response = "HTTP/1.1 \(status) \(reason)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            response += "\(key): \(value)\r\n"
        }
        response += "\r\n"

        var data = Data(response.utf8)
        data.append(body)

        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if keepAlive, error == nil {
                self?.receiveRequest(on: connection, accumulated: Data())
            } else {
                connection.cancel()
            }
        })
    }

    /// Streams a file, honouring a Range header.
    private func sendFile(at url: URL, request: HTTPRequest, on connection: NWConnection) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let totalSize = (attributes[.size] as? NSNumber)?.int64Value,
              let handle = try? FileHandle(forReadingFrom: url) else {
            send(status: 404, reason: "Not Found", body: Data(),
                 contentType: "text/plain", on: connection)
            return
        }

        var start: Int64 = 0
        var end: Int64 = totalSize - 1
        var status = 200
        var reason = "OK"
        var extraHeaders: [String: String] = [:]

        if let range = request.byteRange(totalSize: totalSize) {
            start = range.lowerBound
            end = range.upperBound
            status = 206
            reason = "Partial Content"
            extraHeaders["Content-Range"] = "bytes \(start)-\(end)/\(totalSize)"
        }

        let length = max(0, end - start + 1)

        var header = "HTTP/1.1 \(status) \(reason)\r\n"
        var headers = [
            "Content-Type": "application/octet-stream",
            "Content-Length": String(length),
            "Accept-Ranges": "bytes"
        ]
        let keepAlive = request.keepsAlive
        if !keepAlive { headers["Connection"] = "close" }
        headers.merge(extraHeaders) { _, new in new }
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            header += "\(key): \(value)\r\n"
        }
        header += "\r\n"

        if request.method == "HEAD" {
            try? handle.close()
            connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
                if keepAlive, error == nil {
                    self?.receiveRequest(on: connection, accumulated: Data())
                } else {
                    connection.cancel()
                }
            })
            return
        }

        try? handle.seek(toOffset: UInt64(start))

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.streamChunk(handle: handle,
                              remaining: length,
                              offset: start,
                              total: totalSize,
                              keepAlive: keepAlive,
                              connection: connection)
        })
    }

    private static let chunkSize = 256 * 1024

    /// Sends the next chunk only once the previous one has been handed to the
    /// stack, so memory use stays flat regardless of file size.
    private func streamChunk(handle: FileHandle,
                             remaining: Int64,
                             offset: Int64,
                             total: Int64,
                             keepAlive: Bool,
                             connection: NWConnection) {
        guard remaining > 0 else {
            try? handle.close()
            if keepAlive {
                // Content-Length framed the body, so nothing marks its end on the
                // wire; the connection simply waits for the next request.
                receiveRequest(on: connection, accumulated: Data())
                return
            }
            connection.send(content: nil,
                            contentContext: .finalMessage,
                            isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
            return
        }

        let wanted = Int(min(remaining, Int64(Self.chunkSize)))
        let chunk = (try? handle.read(upToCount: wanted)) ?? Data()

        guard !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }

        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.note {
                $0.bytesSent += Int64(chunk.count)
                $0.lastByteAt = Date()
                $0.recordServed(offset..<(offset + Int64(chunk.count)), total: total)
            }
            self?.streamChunk(handle: handle,
                              remaining: remaining - Int64(chunk.count),
                              offset: offset + Int64(chunk.count),
                              total: total,
                              keepAlive: keepAlive,
                              connection: connection)
        })
    }
}

// MARK: - Request parsing

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let version: String

    /// HTTP/1.1 keeps a connection open unless told otherwise; 1.0 closes unless
    /// asked to keep it.
    var keepsAlive: Bool {
        let connection = headers["connection"]?.lowercased()
        if version.uppercased() == "HTTP/1.0" { return connection == "keep-alive" }
        return connection != "close"
    }

    init?(raw: String) {
        var lines = raw.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }

        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 2 else { return nil }

        method = String(requestLine[0]).uppercased()
        version = requestLine.count >= 3 ? String(requestLine[2]) : "HTTP/1.1"

        // Strip any query string; neither route takes parameters.
        let target = String(requestLine[1])
        path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? target

        var parsed: [String: String] = [:]
        for line in lines {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = String(line[line.startIndex..<separator])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = String(line[line.index(after: separator)...])
                .trimmingCharacters(in: .whitespaces)
            parsed[name] = value
        }
        headers = parsed
    }

    /// Parses `Range: bytes=start-end`, clamped to the file.
    ///
    /// Only a single range is honoured. Multipart ranges are legal HTTP but the
    /// installer does not use them, and answering with the full body is a valid
    /// response to a range request anyway.
    func byteRange(totalSize: Int64) -> ClosedRange<Int64>? {
        guard let raw = headers["range"],
              raw.lowercased().hasPrefix("bytes=") else { return nil }

        let spec = String(raw.dropFirst("bytes=".count))
        guard !spec.contains(",") else { return nil }

        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let startText = String(parts[0])
        let endText = String(parts[1])

        var start: Int64
        var end: Int64

        if startText.isEmpty {
            // Suffix form: "bytes=-500" means the final 500 bytes.
            guard let suffix = Int64(endText), suffix > 0 else { return nil }
            start = max(0, totalSize - suffix)
            end = totalSize - 1
        } else {
            guard let parsedStart = Int64(startText) else { return nil }
            start = parsedStart
            // An empty `endText` genuinely means "to EOF" ("bytes=100-"), but
            // `?? (totalSize - 1)` treated anything unparseable the same way
            // - "bytes=100-abc" answered with 206 covering byte 100 through
            // the end instead of being rejected as malformed.
            if endText.isEmpty {
                end = totalSize - 1
            } else {
                guard let parsedEnd = Int64(endText) else { return nil }
                end = parsedEnd
            }
        }

        guard start >= 0, start < totalSize else { return nil }
        end = min(end, totalSize - 1)
        guard end >= start else { return nil }

        return start...end
    }
}
