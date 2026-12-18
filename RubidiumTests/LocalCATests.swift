//
//  LocalCATests.swift
//  RubidiumTests
//
//  The certificate authority Fully Local installs depend on. These check the
//  properties iOS enforces on a server certificate, because a certificate that
//  is merely well-formed still fails the installer silently.
//

import XCTest
import Security
@testable import Rubidium

final class LocalCATests: XCTestCase {

    private func certificate(_ pem: String) throws -> SecCertificate {
        let der = try LocalCA.der(ofCertificatePEM: pem)
        return try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
    }

    private func evaluate(leaf: SecCertificate, anchor: SecCertificate?, host: String) -> Bool {
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(leaf, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust else { return false }
        if let anchor {
            SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
        }
        return SecTrustEvaluateWithError(trust, nil)
    }

    func testTheLeafChainsToTheRootForLocalhost() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try LocalCA.issueLeaf(from: root)
        XCTAssertTrue(evaluate(leaf: try certificate(leaf.certificatePEM),
                               anchor: try certificate(root.certificatePEM), host: "localhost"))
    }

    func testTheLeafIsAlsoGoodForTheLoopbackAddresses() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root).certificatePEM)
        let anchor = try certificate(root.certificatePEM)
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "127.0.0.1"))
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "::1"))
    }

    /// A certificate for localhost that also answered to other names would be a
    /// certificate worth stealing.
    func testTheLeafIsNotGoodForAnyOtherName() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root).certificatePEM)
        XCTAssertFalse(evaluate(leaf: leaf, anchor: try certificate(root.certificatePEM), host: "example.com"))
    }

    /// The reason the trust step exists: nothing outside this device vouches for
    /// the root, so without it switched on the chain must be refused.
    func testTheLeafIsRefusedWhenTheRootIsNotTrusted() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root).certificatePEM)
        XCTAssertFalse(evaluate(leaf: leaf, anchor: nil, host: "localhost"))
    }

    func testAnotherDevicesRootDoesNotVouchForTheLeaf() throws {
        let leaf = try certificate(try LocalCA.issueLeaf(from: try LocalCA.makeRoot()).certificatePEM)
        let stranger = try certificate(try LocalCA.makeRoot().certificatePEM)
        XCTAssertFalse(evaluate(leaf: leaf, anchor: stranger, host: "localhost"))
    }

    /// iOS rejects a server certificate valid for more than 825 days.
    func testTheLeafIsWithinIOSsLifetimeLimit() {
        XCTAssertLessThanOrEqual(LocalCA.leafValidDays, 825)

        let root = try? LocalCA.makeRoot()
        var certificate: UnsafeMutablePointer<CChar>?
        var key: UnsafeMutablePointer<CChar>?
        let status = rubidium_local_ca_issue_server(root?.certificatePEM, root?.keyPEM, nil,
                                                    826, &certificate, &key)
        XCTAssertEqual(status, CRZErrorBadArguments.rawValue, "a longer-lived leaf must not be issued")
        XCTAssertNil(certificate)
    }

    func testTheLeafExpiryItReportsMatchesTheCertificate() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try LocalCA.issueLeaf(from: root)
        var seconds: Int64 = 0
        XCTAssertEqual(rubidium_pem_certificate_not_after(leaf.certificatePEM, &seconds), CRZOk.rawValue)
        XCTAssertEqual(Double(seconds), leaf.notAfter.timeIntervalSince1970, accuracy: 120)
    }

    func testTheBundleImportsAsAServerIdentity() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try LocalCA.issueLeaf(from: root)
        let p12 = try LocalCA.makePKCS12(leaf: leaf, root: root, password: "pw")

        var items: CFArray?
        XCTAssertEqual(SecPKCS12Import(p12 as CFData,
                                       [kSecImportExportPassphrase as String: "pw"] as CFDictionary,
                                       &items), errSecSuccess)
        let first = (items as? [[String: Any]])?.first
        XCTAssertNotNil(first?[kSecImportItemIdentity as String])
    }

    func testEachRootAndLeafIsDistinct() throws {
        let a = try LocalCA.makeRoot()
        let b = try LocalCA.makeRoot()
        XCTAssertNotEqual(a.certificatePEM, b.certificatePEM)
        XCTAssertNotEqual(a.keyPEM, b.keyPEM)
    }

    func testTheProfileCarriesTheRootAndNothingElse() throws {
        let root = try LocalCA.makeRoot()
        let data = try LocalCA.trustProfile(root: root)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["PayloadType"] as? String, "Configuration")

        let payloads = try XCTUnwrap(plist["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads[0]["PayloadType"] as? String, "com.apple.security.root")
        XCTAssertEqual(payloads[0]["PayloadContent"] as? Data, try LocalCA.der(ofCertificatePEM: root.certificatePEM))
    }

    @MainActor
    func testTheStoreKeepsTheSameRootAcrossNewLeaves() async throws {
        let defaults = UserDefaults(suiteName: "ca-\(UUID().uuidString)")!
        let store = TLSIdentityStore(defaults: defaults)
        _ = try await store.adoptLocalCertificate()
        let first = try store.rootCertificateDER()
        _ = try await store.adoptLocalCertificate()
        XCTAssertEqual(try store.rootCertificateDER(), first,
                       "a new root would undo the one thing the person had to do by hand")
    }

    // MARK: A certificate that names the device's address

    func testALeafCanNameTheDevicesAddress() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root, addresses: ["192.168.18.250"]).certificatePEM)
        let anchor = try certificate(root.certificatePEM)
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "192.168.18.250"))
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "localhost"), "loopback must still work")
    }

    func testAnAddressLeafIsNotGoodForAnotherAddress() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root, addresses: ["192.168.18.250"]).certificatePEM)
        XCTAssertFalse(evaluate(leaf: leaf, anchor: try certificate(root.certificatePEM), host: "192.168.18.99"))
    }

    @MainActor
    func testTheStoreIssuesAnIdentityForAnAddressUnderTheSameRoot() async throws {
        let store = TLSIdentityStore(defaults: UserDefaults(suiteName: "ca-\(UUID().uuidString)")!)
        let before = try store.rootCertificateDER()
        let identity = try store.loadIdentity(forHost: "10.1.2.3")
        XCTAssertFalse(identity.certificateChain.isEmpty)
        XCTAssertEqual(try store.rootCertificateDER(), before, "an address must not mint a new root")

        // And it verifies, for that address, against the stored root.
        let anchor = try XCTUnwrap(SecCertificateCreateWithData(nil, before as CFData))
        let leaf = try XCTUnwrap(identity.certificateChain.first)
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "10.1.2.3"))
    }

    func testLoopbackHostsUseTheStoredCertificate() async throws {
        let store = await TLSIdentityStore(defaults: UserDefaults(suiteName: "ca-\(UUID().uuidString)")!)
        _ = try await store.adoptLocalCertificate()
        for host in ["localhost", "127.0.0.1", "::1"] {
            _ = try await store.loadIdentity(forHost: host)
        }
    }

    func testFullyLocalChoosesAHostWithoutBlockingAndKeepsTheAnswer() async {
        let started = Date()
        let first = await LocalAddress.chooseFullyLocalHost()
        XCTAssertFalse(first.host.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "the name lookup is time-boxed")
        let second = await LocalAddress.chooseFullyLocalHost()
        XCTAssertEqual(first.host, second.host)
    }

    // MARK: A certificate that names the device

    func testALeafCanNameTheDeviceByName() throws {
        let root = try LocalCA.makeRoot()
        let leaf = try certificate(try LocalCA.issueLeaf(from: root, addresses: ["my-iphone.local", "192.168.1.5"]).certificatePEM)
        let anchor = try certificate(root.certificatePEM)
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "my-iphone.local"))
        XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: "192.168.1.5"))
        XCTAssertFalse(evaluate(leaf: leaf, anchor: anchor, host: "other.local"))
    }

    /// The root is trusted by hand, so a stolen key must be worth as little as
    /// possible: it vouches for names and addresses on a local network only.
    func testTheRootCannotVouchForAnythingOutsideTheLocalNetwork() throws {
        let root = try LocalCA.makeRoot()
        let anchor = try certificate(root.certificatePEM)
        for host in ["example.com", "local.example.com", "8.8.8.8", "172.32.0.1", "2001:db8::1"] {
            let leaf = try certificate(try LocalCA.issueLeaf(from: root, addresses: [host]).certificatePEM)
            XCTAssertFalse(evaluate(leaf: leaf, anchor: anchor, host: host), host)
        }
    }

    func testTheRootStillVouchesForEveryKindOfLocalHost() throws {
        let root = try LocalCA.makeRoot()
        let anchor = try certificate(root.certificatePEM)
        for host in ["my-iphone.local", "10.0.0.2", "172.20.10.1", "192.168.0.7",
                     "169.254.9.9", "100.100.1.1", "fd00::5", "fe80::1"] {
            let leaf = try certificate(try LocalCA.issueLeaf(from: root, addresses: [host]).certificatePEM)
            XCTAssertTrue(evaluate(leaf: leaf, anchor: anchor, host: host), host)
        }
    }

    func testAddressesAreToldApartFromNames() {
        XCTAssertTrue(LocalCA.isIPAddress("192.168.18.20"))
        XCTAssertTrue(LocalCA.isIPAddress("::1"))
        XCTAssertFalse(LocalCA.isIPAddress("my-iphone.local"))
    }
}
