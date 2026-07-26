//
//  LocalHTTPSServer.swift
//  Crucible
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

    var errorDescription: String? {
        switch self {
        case .identityUnavailable(let underlying):
            return "The TLS certificate could not be loaded: \(underlying.localizedDescription)"
        case .listenerFailed(let underlying):
            return "The local server could not start: \(underlying.localizedDescription)"
        case .noPortAssigned:
            return "The local server started but was not assigned a port."
        case .notRunning:
            return "The local server is not running."
        }
    }
}

// MARK: - Payload

/// What one install serves.
struct ServedPayload {
    let manifest: Data
    let ipaURL: URL
    /// Path component for the IPA, e.g. "payload.ipa".
    let ipaName: String

    var manifestPath: String { "/manifest.plist" }
    var ipaPath: String { "/\(ipaName)" }
}

// MARK: - Server

final class LocalHTTPSServer {

    private let queue = DispatchQueue(label: "app.crucible.httpserver")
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

    // MARK: Lifecycle

    /// Starts the listener and returns the assigned port.
    func start(identity: TLSIdentity, payload: ServedPayload) async throws -> UInt16 {
        stop()

        guard let securityIdentity = identity.makeSecurityIdentity() else {
            throw LocalServerError.identityUnavailable(
                underlying: TLSIdentityError.noIdentityFound)
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions,
                                                securityIdentity)
        // The installer negotiates modern TLS; there is no reason to allow less.
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions,
                                                          .TLSv12)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true

        let parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        parameters.allowLocalEndpointReuse = true
        // Loopback only. Nothing here should ever be reachable off-device.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)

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
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    if let port = listener.port?.rawValue {
                        continuation.resume(returning: port)
                    } else {
                        continuation.resume(throwing: LocalServerError.noPortAssigned)
                    }
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: LocalServerError.listenerFailed(underlying: error))
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: LocalServerError.notRunning)
                default:
                    break
                }
            }
            listener.start(queue: queue)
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

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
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
            send(status: 200, reason: "OK",
                 body: request.method == "HEAD" ? Data() : payload.manifest,
                 contentType: "text/xml",
                 declaredLength: payload.manifest.count,
                 on: connection)

        case payload.ipaPath:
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
                      on connection: NWConnection) {

        var headers = [
            "Content-Type": contentType,
            "Content-Length": String(declaredLength ?? body.count),
            "Accept-Ranges": "bytes",
            // Closing after each response avoids a keep-alive state machine.
            // The installer simply opens a new connection per range.
            "Connection": "close"
        ]
        headers.merge(extraHeaders) { _, new in new }

        var response = "HTTP/1.1 \(status) \(reason)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            response += "\(key): \(value)\r\n"
        }
        response += "\r\n"

        var data = Data(response.utf8)
        data.append(body)

        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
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
            "Accept-Ranges": "bytes",
            "Connection": "close"
        ]
        headers.merge(extraHeaders) { _, new in new }
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            header += "\(key): \(value)\r\n"
        }
        header += "\r\n"

        if request.method == "HEAD" {
            try? handle.close()
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                connection.cancel()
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
                              connection: connection)
        })
    }

    private static let chunkSize = 256 * 1024

    /// Sends the next chunk only once the previous one has been handed to the
    /// stack, so memory use stays flat regardless of file size.
    private func streamChunk(handle: FileHandle, remaining: Int64, connection: NWConnection) {
        guard remaining > 0 else {
            try? handle.close()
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
            self?.streamChunk(handle: handle,
                              remaining: remaining - Int64(chunk.count),
                              connection: connection)
        })
    }
}

// MARK: - Request parsing

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]

    init?(raw: String) {
        var lines = raw.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }

        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 2 else { return nil }

        method = String(requestLine[0]).uppercased()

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
            end = Int64(endText) ?? (totalSize - 1)
        }

        guard start >= 0, start < totalSize else { return nil }
        end = min(end, totalSize - 1)
        guard end >= start else { return nil }

        return start...end
    }
}
