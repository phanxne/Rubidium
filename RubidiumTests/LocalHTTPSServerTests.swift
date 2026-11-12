//
//  LocalHTTPSServerTests.swift
//  RubidiumTests
//
//  The install server, started for real and spoken to over TLS.
//
//  Everything else about the install path is tested in pieces: the manifest's
//  structure, the Range header parser, the certificate. None of it ran the
//  server. These do, because the failures that matter are in how the pieces
//  behave together over time - an installer fetches the manifest when the prompt
//  appears and the IPA only after somebody taps Install, which can be well over
//  the ten seconds the server's startup window lasts.
//
//  The certificate is a throwaway self-signed one, and the client trusts it
//  explicitly; what is under test is the server, not the certificate chain.
//

import XCTest
import Security
import UIKit
@testable import Rubidium

final class LocalHTTPSServerTests: XCTestCase {

    // MARK: Fixtures

    /// A self-signed certificate for rubidium-test.invalid, valid ten years.
    private static let p12Base64 =
        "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"
      + "8TXZSSeEEeTDAgIIAA=="

    private func makeIdentity() throws -> TLSIdentity {
        let data = try XCTUnwrap(Data(base64Encoded: Self.p12Base64))
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData,
                                     [kSecImportExportPassphrase as String: "test"] as CFDictionary,
                                     &items)
        XCTAssertEqual(status, errSecSuccess)
        let first = try XCTUnwrap((items as? [[String: Any]])?.first)
        let identity = first[kSecImportItemIdentity as String] as! SecIdentity
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        return TLSIdentity(secIdentity: identity,
                           certificateChain: [try XCTUnwrap(certificate)],
                           commonName: "rubidium-test.invalid")
    }

    /// Accepts the throwaway certificate and nothing else about it.
    private final class TrustingDelegate: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    private let delegate = TrustingDelegate()

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private func get(_ path: String, host: String = "127.0.0.1", port: UInt16,
                     range: String? = nil) async throws -> (HTTPURLResponse, Data) {
        var request = URLRequest(url: URL(string: "https://\(host):\(port)\(path)")!)
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        let (data, response) = try await session().data(for: request)
        return (response as! HTTPURLResponse, data)
    }

    /// A file of known, position-dependent bytes, so a ranged read can be
    /// checked against what it should contain.
    private func makeIPA(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("served-\(UUID().uuidString).ipa")
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func payload(ipa: URL) throws -> ServedPayload {
        let manifest = try XCTUnwrap(ManifestBuilder.make(
            bundleIdentifier: "com.example.app",
            bundleVersion: "1.0",
            title: "Example",
            ipaURL: URL(string: "https://127.0.0.1/payload.ipa")!))
        return ServedPayload(manifest: manifest, ipaURL: ipa, ipaName: "payload.ipa")
    }

    // MARK: What it serves

    func testServesTheManifestAndTheWholeIPA() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 300_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        let (manifestResponse, manifest) = try await get("/manifest.plist", port: port)
        XCTAssertEqual(manifestResponse.statusCode, 200)
        XCTAssertNotNil(try? PropertyListSerialization.propertyList(from: manifest, format: nil))

        let (ipaResponse, body) = try await get("/payload.ipa", port: port)
        XCTAssertEqual(ipaResponse.statusCode, 200)
        XCTAssertEqual(body, try Data(contentsOf: ipa))

        XCTAssertTrue(server.delivery.manifestWasFetched)
        XCTAssertTrue(server.delivery.payloadWasRead)
    }

    /// The installer reads large IPAs in ranges. A 206 with the wrong bytes is
    /// the kind of fault that surfaces as "unable to install" with no detail.
    func testARangedReadReturnsExactlyThoseBytes() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 100_000)
        let whole = try Data(contentsOf: ipa)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        let (response, body) = try await get("/payload.ipa", port: port, range: "bytes=1000-1999")
        XCTAssertEqual(response.statusCode, 206)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Range"), "bytes 1000-1999/100000")
        XCTAssertEqual(body, whole[1000...1999])
    }

    // MARK: Laid out as Feather's is

    /// The installer fetches the two images named in the manifest. They have to
    /// be there, and be PNGs.
    func testServesTheTwoManifestImages() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        var served = try payload(ipa: ipa)
        served.displayImage = InstallIcon.png(side: InstallIcon.displaySide)
        served.fullSizeImage = InstallIcon.png(side: InstallIcon.fullSide)
        let port = try await server.start(identity: try makeIdentity(), payload: served)

        for (path, side) in [("/app57x57.png", 57), ("/app512x512.png", 512)] {
            let (response, body) = try await get(path, port: port)
            XCTAssertEqual(response.statusCode, 200, path)
            XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "image/png")
            let image = try XCTUnwrap(UIImage(data: body), "\(path) is not a decodable image")
            XCTAssertEqual(Int(image.size.width * image.scale), side)
        }
    }

    /// The manifest lives at whatever name the payload gives it, not at a fixed
    /// one.
    func testServesTheManifestAtItsOwnName() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        var served = try payload(ipa: ipa)
        served.manifestName = "\(UUID().uuidString).plist"
        let port = try await server.start(identity: try makeIdentity(), payload: served)

        let (named, _) = try await get(served.manifestPath, port: port)
        XCTAssertEqual(named.statusCode, 200)
        let (fixed, _) = try await get("/manifest.plist", port: port)
        XCTAssertEqual(fixed.statusCode, 404)
    }

    /// Feather listens somewhere in 4000-8000. So does this, by default.
    func testListensInFeathersPortRangeByDefault() async throws {
        let server = LocalHTTPSServer()
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))
        XCTAssertTrue((4000...8000).contains(port), "port \(port)")
    }

    /// A taken port is skipped, not fatal.
    func testATakenPortIsSkipped() async throws {
        let blocker = LocalHTTPSServer(ports: .anyAvailable)
        defer { blocker.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        let taken = try await blocker.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        // A range of exactly two ports, one of which is occupied.
        let server = LocalHTTPSServer(ports: .random(taken...(taken &+ 1)))
        defer { server.stop() }
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))
        XCTAssertNotEqual(port, taken)
    }

    func testEachInstallGetsItsOwnNames() {
        let first = InstallEndpoints(hostname: "h.example")
        let second = InstallEndpoints(hostname: "h.example")
        XCTAssertNotEqual(first.manifestName, second.manifestName)
        XCTAssertNotEqual(first.ipaName, second.ipaName)
        XCTAssertTrue(first.manifestName.hasSuffix(".plist"))
        XCTAssertTrue(first.ipaName.hasSuffix(".ipa"))
        XCTAssertEqual(first.url(first.ipaName, port: 5000)?.absoluteString,
                       "https://h.example:5000/\(first.ipaName)")
    }

    /// Several requests on one connection, as Feather's server allows. The
    /// second reuses the first's TLS session rather than starting a new one.
    func testKeepsAConnectionOpenAcrossRequests() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 50_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 1
        let metrics = MetricsRecorder()
        let shared = URLSession(configuration: configuration, delegate: metrics, delegateQueue: nil)

        for path in ["/manifest.plist", "/payload.ipa", "/manifest.plist"] {
            let url = URL(string: "https://127.0.0.1:\(port)\(path)")!
            let (_, response) = try await shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, path)
        }

        XCTAssertGreaterThanOrEqual(metrics.reused.count, 3)
        XCTAssertEqual(metrics.reused.suffix(2), [true, true],
                       "later requests should have reused the first connection: \(metrics.reused)")
    }

    /// A client that asks for the connection to close gets that.
    func testHonoursAnExplicitCloseRequest() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/manifest.plist")!)
        request.setValue("close", forHTTPHeaderField: "Connection")
        let (_, response) = try await session().data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Connection"), "close")
    }

    func testRequestsSayWhetherTheyWantTheConnectionKept() throws {
        XCTAssertTrue(try XCTUnwrap(HTTPRequest(raw: "GET / HTTP/1.1\r\nHost: x")).keepsAlive)
        XCTAssertFalse(try XCTUnwrap(HTTPRequest(raw: "GET / HTTP/1.1\r\nConnection: close")).keepsAlive)
        XCTAssertFalse(try XCTUnwrap(HTTPRequest(raw: "GET / HTTP/1.0\r\nHost: x")).keepsAlive)
        XCTAssertTrue(try XCTUnwrap(HTTPRequest(raw: "GET / HTTP/1.0\r\nConnection: keep-alive")).keepsAlive)
    }

    /// Feather's server is reachable on the network, not only on loopback.
    func testIsReachableOnEveryInterface() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 1_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        // Some address that is not 127.0.0.1: the first non-loopback IPv4 the
        // machine has. A listener bound to loopback alone refuses this.
        guard let address = Self.nonLoopbackIPv4() else {
            throw XCTSkip("this machine has no non-loopback IPv4 address")
        }
        let (response, _) = try await get("/manifest.plist", host: address, port: port)
        XCTAssertEqual(response.statusCode, 200)
    }

    private static func nonLoopbackIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            if entry.ifa_addr.pointee.sa_family == UInt8(AF_INET),
               (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(entry.ifa_addr, socklen_t(entry.ifa_addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: host)
                }
            }
            cursor = entry.ifa_next
        }
        return nil
    }

    private final class MetricsRecorder: NSObject, URLSessionTaskDelegate, URLSessionDelegate {
        var reused: [Bool] = []
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didFinishCollecting metrics: URLSessionTaskMetrics) {
            reused.append(metrics.transactionMetrics.last?.isReusedConnection ?? false)
        }
        func urlSession(_ session: URLSession,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil); return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    // MARK: Plain HTTP, for Semi Local

    /// With no identity the server speaks plain HTTP, serves the install page,
    /// and counts a load of that page as the install having started - because in
    /// this mode the manifest is somebody else's to serve.
    func testServesPlainHTTPWithAnInstallPage() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 40_000)
        var served = try payload(ipa: ipa)
        served.installPage = Data("<html>redirect</html>".utf8)
        let port = try await server.start(identity: nil, payload: served)

        XCTAssertFalse(server.delivery.started)

        let page = try await URLSession(configuration: .ephemeral)
            .data(from: URL(string: "http://127.0.0.1:\(port)\(served.installPagePath)")!)
        XCTAssertEqual((page.1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((page.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/html")
        XCTAssertEqual(String(decoding: page.0, as: UTF8.self), "<html>redirect</html>")
        XCTAssertTrue(server.delivery.started, "loading the install page is the install starting")
        XCTAssertFalse(server.delivery.manifestWasFetched)

        let file = try await URLSession(configuration: .ephemeral)
            .data(from: URL(string: "http://127.0.0.1:\(port)/payload.ipa")!)
        XCTAssertEqual(file.0, try Data(contentsOf: ipa))
        XCTAssertTrue(server.delivery.payloadCompleted)
    }

    // MARK: What it does over time

    /// The regression this file exists for. Start the server, let the startup
    /// window pass, then ask for the IPA - which is exactly what iOS does when
    /// somebody takes a while over the install prompt.
    func testStillServesAfterTheStartupWindowCloses() async throws {
        let server = LocalHTTPSServer(startTimeout: 1, ports: .anyAvailable)
        defer { server.stop() }
        let ipa = try makeIPA(bytes: 50_000)
        let port = try await server.start(identity: try makeIdentity(), payload: try payload(ipa: ipa))

        try await Task.sleep(nanoseconds: 2_500_000_000)

        let (manifestResponse, _) = try await get("/manifest.plist", port: port)
        XCTAssertEqual(manifestResponse.statusCode, 200,
                       "the manifest stopped being served once the startup window closed")
        let (ipaResponse, _) = try await get("/payload.ipa", port: port)
        XCTAssertEqual(ipaResponse.statusCode, 200,
                       "the IPA stopped being served once the startup window closed")
    }
}

// MARK: - The whole pre-install path, as the app runs it

/// Everything Rubidium does before it asks iOS to install anything, run with the
/// app's own code and the real certificate service: download the certificate,
/// pack it, store it in the Keychain, load it back, start the server with it,
/// and connect to that server by its real hostname the way the installer will.
///
/// The certificate the app makes, the server that presents it, and a client that
/// trusts only the root the app made - together, through the code that ships.
///
/// Default system trust cannot be asked here: the root is this device's own and
/// nobody has switched it on in the test runner. Anchoring the client to that root
/// and evaluating the real chain, with the real hostname policy, is the same
/// question with the one user step supplied.
@MainActor
final class InstallPreflightIntegrationTests: XCTestCase {

    func testTheStoredCertificateIsTrustedWhenItsRootIsTrusted() async throws {
        let store = TLSIdentityStore(defaults: UserDefaults(suiteName: "preflight-\(UUID().uuidString)")!)
        _ = try await store.adoptLocalCertificate()
        XCTAssertTrue(store.isConfigured)
        XCTAssertEqual(store.hostname, "localhost")

        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let payload = ServedPayload(manifest: Data("ok".utf8),
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "none.ipa")
        let port = try await server.start(identity: try store.loadIdentity(), payload: payload)

        let session = URLSession(configuration: .ephemeral,
                                 delegate: AnchoredTrust(rootDER: try store.rootCertificateDER()),
                                 delegateQueue: nil)
        let url = try XCTUnwrap(URL(string: "https://localhost:\(port)\(payload.manifestPath)"))
        let (data, response) = try await session.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
    }

    /// The other half: without the root trusted, the handshake must be refused,
    /// or the trust step would be decoration.
    func testTheStoredCertificateIsRefusedWhenItsRootIsNotTrusted() async throws {
        let store = TLSIdentityStore(defaults: UserDefaults(suiteName: "preflight-\(UUID().uuidString)")!)
        _ = try await store.adoptLocalCertificate()

        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let payload = ServedPayload(manifest: Data("ok".utf8),
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "none.ipa")
        let port = try await server.start(identity: try store.loadIdentity(), payload: payload)

        let url = try XCTUnwrap(URL(string: "https://localhost:\(port)\(payload.manifestPath)"))
        do {
            _ = try await URLSession(configuration: .ephemeral).data(from: url)
            XCTFail("an untrusted root was accepted")
        } catch {
            // Expected.
        }
    }
}

/// Trusts a server only if its chain leads to one given root, evaluated with the
/// system's own SSL policy for the real hostname. It accepts nothing else.
final class AnchoredTrust: NSObject, URLSessionDelegate {
    private let rootDER: Data
    init(rootDER: Data) { self.rootDER = rootDER }

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let root = SecCertificateCreateWithData(nil, rootDER as CFData) else {
            return completionHandler(.performDefaultHandling, nil)
        }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, challenge.protectionSpace.host as CFString))
        SecTrustSetAnchorCertificates(trust, [root] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// When a server that is still up should be left alone, and when a new install
/// may take it over.
final class DeliveryTransferTests: XCTestCase {

    private func delivery(requests: Int = 1, completed: Bool = false,
                          lastByteSecondsAgo: TimeInterval? = 1) -> LocalHTTPSServer.Delivery {
        var d = LocalHTTPSServer.Delivery()
        d.payloadRequests = requests
        d.payloadCompleted = completed
        d.lastByteAt = lastByteSecondsAgo.map { Date().addingTimeInterval(-$0) }
        return d
    }

    func testAnActiveReadIsATransfer() {
        XCTAssertTrue(delivery().isTransferring)
    }

    /// The case that was refused: iOS began, the person cancelled, and the server
    /// is up with nothing moving.
    func testAStalledReadIsNotATransfer() {
        XCTAssertFalse(delivery(lastByteSecondsAgo: 60).isTransferring)
    }

    func testNothingRequestedIsNotATransfer() {
        XCTAssertFalse(delivery(requests: 0, lastByteSecondsAgo: nil).isTransferring)
        // Asked for, nothing sent yet - the prompt cancelled before the download.
        XCTAssertFalse(delivery(lastByteSecondsAgo: nil).isTransferring)
    }

    func testAFinishedReadIsNotATransfer() {
        XCTAssertFalse(delivery(completed: true).isTransferring)
    }
}

