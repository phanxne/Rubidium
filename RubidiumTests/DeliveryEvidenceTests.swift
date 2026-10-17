//
//  DeliveryEvidenceTests.swift
//  RubidiumTests
//
//  What the server can say about a connection that never became a request.
//

import XCTest
@testable import Rubidium

@MainActor
final class DeliveryEvidenceTests: XCTestCase {

    private func serve(on server: LocalHTTPSServer) async throws -> (port: UInt16, store: TLSIdentityStore) {
        let store = TLSIdentityStore(defaults: UserDefaults(suiteName: "evidence-\(UUID().uuidString)")!)
        _ = try await store.adoptLocalCertificate()
        let payload = ServedPayload(manifest: Data("ok".utf8),
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "n.ipa")
        let port = try await server.start(identity: try store.loadIdentity(), payload: payload)
        return (port, store)
    }

    /// A client that walks away from the certificate leaves a connection that
    /// reached the server and never finished the handshake - the case the install
    /// log has to be able to name.
    func testAClientThatRejectsTheCertificateIsRecordedAsSuch() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let (port, _) = try await serve(on: server)

        let url = try XCTUnwrap(URL(string: "https://localhost:\(port)/manifest.plist"))
        do { _ = try await URLSession(configuration: .ephemeral).data(from: url) }
        catch { /* the client refuses the untrusted root, which is the point */ }
        try await Task.sleep(nanoseconds: 500_000_000)

        let delivery = server.delivery
        XCTAssertGreaterThanOrEqual(delivery.connectionsAccepted, 1)
        XCTAssertEqual(delivery.handshakesCompleted, 0)
        XCTAssertFalse(delivery.started)

        let lines = InstallCoordinator.connectionEvidence(delivery)
        XCTAssertTrue(lines.contains { $0.contains("did not accept the certificate") }, "\(lines)")
    }

    func testATrustedClientCompletesTheHandshake() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let (port, store) = try await serve(on: server)

        let session = URLSession(configuration: .ephemeral,
                                 delegate: AnchoredTrust(rootDER: try store.rootCertificateDER()),
                                 delegateQueue: nil)
        let url = try XCTUnwrap(URL(string: "https://localhost:\(port)/manifest.plist"))
        _ = try? await session.data(from: url)

        XCTAssertGreaterThanOrEqual(server.delivery.handshakesCompleted, 1)
    }

    func testNothingConnectingIsSaidPlainly() {
        let lines = InstallCoordinator.connectionEvidence(LocalHTTPSServer.Delivery())
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("never opened one"))
    }
}
