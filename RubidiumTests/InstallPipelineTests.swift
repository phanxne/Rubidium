//
//  InstallPipelineTests.swift
//  RubidiumTests
//
//  Pure-logic coverage for the install path. The parts that need a real
//  certificate and working DNS are covered by the in-app Diagnostics screen
//  instead - they cannot be asserted from a test bundle.
//

import XCTest
@testable import Rubidium

final class ManifestBuilderTests: XCTestCase {

    private func manifest(bundleIdentifier: String = "com.example.app",
                          version: String = "1.2.3",
                          title: String = "Example",
                          urlString: String = "https://install.example.com:8443/payload.ipa")
    throws -> [String: Any] {
        let data = try XCTUnwrap(ManifestBuilder.make(
            bundleIdentifier: bundleIdentifier,
            bundleVersion: version,
            title: title,
            ipaURL: try XCTUnwrap(URL(string: urlString))))

        let plist = try PropertyListSerialization.propertyList(from: data,
                                                               options: [],
                                                               format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    /// The OTA manifest layout is fixed; iOS rejects anything else without
    /// explanation.
    func testManifestHasRequiredStructure() throws {
        let plist = try manifest()

        let items = try XCTUnwrap(plist["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)

        let assets = try XCTUnwrap(items[0]["assets"] as? [[String: Any]])
        XCTAssertEqual(assets.count, 1)
        XCTAssertEqual(assets[0]["kind"] as? String, "software-package")
        XCTAssertEqual(assets[0]["url"] as? String,
                       "https://install.example.com:8443/payload.ipa")

        let metadata = try XCTUnwrap(items[0]["metadata"] as? [String: Any])
        XCTAssertEqual(metadata["bundle-identifier"] as? String, "com.example.app")
        XCTAssertEqual(metadata["bundle-version"] as? String, "1.2.3")
        XCTAssertEqual(metadata["kind"] as? String, "software")
        XCTAssertEqual(metadata["title"] as? String, "Example")
    }

    /// The identifier in the manifest must be the post-rewrite one, or iOS
    /// fails the install with no useful message.
    func testManifestUsesTheIdentifierItWasGiven() throws {
        let plist = try manifest(bundleIdentifier: "com.example.app.resigned")
        let items = try XCTUnwrap(plist["items"] as? [[String: Any]])
        let metadata = try XCTUnwrap(items[0]["metadata"] as? [String: Any])
        XCTAssertEqual(metadata["bundle-identifier"] as? String, "com.example.app.resigned")
    }

    /// Feather embeds the manifest URL as it is, and installs with it on the
    /// same devices, so this does too. An earlier version percent-encoded it on
    /// the belief that unescaped slashes would be dropped; nothing ever
    /// established that.
    func testInstallURLEmbedsTheManifestURLAsItIs() throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://install.example.com:8443/abc.plist"))
        let installURL = try XCTUnwrap(ManifestBuilder.installURL(manifestURL: manifestURL))

        XCTAssertEqual(installURL.absoluteString,
                       "itms-services://?action=download-manifest&url=https://install.example.com:8443/abc.plist")
    }

    /// Package, display image, full-size image - the three assets Feather's
    /// manifests carry.
    func testManifestCanCarryTheTwoImages() throws {
        let data = try XCTUnwrap(ManifestBuilder.make(
            bundleIdentifier: "com.example.app",
            bundleVersion: "1.0",
            title: "Example",
            ipaURL: try XCTUnwrap(URL(string: "https://h.example:5000/a.ipa")),
            displayImageURL: URL(string: "https://h.example:5000/app57x57.png"),
            fullSizeImageURL: URL(string: "https://h.example:5000/app512x512.png")))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil)
                                  as? [String: Any])
        let item = try XCTUnwrap((plist["items"] as? [[String: Any]])?.first)
        let assets = try XCTUnwrap(item["assets"] as? [[String: Any]])

        XCTAssertEqual(assets.compactMap { $0["kind"] as? String },
                       ["software-package", "display-image", "full-size-image"])
        XCTAssertEqual(assets[1]["url"] as? String, "https://h.example:5000/app57x57.png")
    }
}

final class HTTPRangeTests: XCTestCase {

    private func request(range: String?) -> HTTPRequest? {
        var raw = "GET /payload.ipa HTTP/1.1\r\nHost: install.example.com\r\n"
        if let range { raw += "Range: \(range)\r\n" }
        return HTTPRequest(raw: raw)
    }

    func testParsesRequestLine() throws {
        let parsed = try XCTUnwrap(request(range: nil))
        XCTAssertEqual(parsed.method, "GET")
        XCTAssertEqual(parsed.path, "/payload.ipa")
        XCTAssertEqual(parsed.headers["host"], "install.example.com")
    }

    func testStripsQueryStringFromPath() throws {
        let parsed = try XCTUnwrap(HTTPRequest(raw: "GET /manifest.plist?v=2 HTTP/1.1\r\n"))
        XCTAssertEqual(parsed.path, "/manifest.plist")
    }

    func testNoRangeHeaderMeansWholeFile() throws {
        let parsed = try XCTUnwrap(request(range: nil))
        XCTAssertNil(parsed.byteRange(totalSize: 1000))
    }

    func testClosedRange() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=0-499"))
        XCTAssertEqual(parsed.byteRange(totalSize: 1000), 0...499)
    }

    /// The installer commonly asks for an open-ended range to stream the rest.
    func testOpenEndedRangeClampsToFileEnd() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=500-"))
        XCTAssertEqual(parsed.byteRange(totalSize: 1000), 500...999)
    }

    func testSuffixRangeReturnsFinalBytes() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=-200"))
        XCTAssertEqual(parsed.byteRange(totalSize: 1000), 800...999)
    }

    func testRangeBeyondFileEndIsClamped() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=900-5000"))
        XCTAssertEqual(parsed.byteRange(totalSize: 1000), 900...999)
    }

    func testRangeStartingPastEndIsRejected() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=2000-3000"))
        XCTAssertNil(parsed.byteRange(totalSize: 1000))
    }

    /// Multipart ranges are legal HTTP but the installer does not use them;
    /// answering with the whole body is a valid response.
    func testMultipartRangeFallsBackToWholeFile() throws {
        let parsed = try XCTUnwrap(request(range: "bytes=0-99,200-299"))
        XCTAssertNil(parsed.byteRange(totalSize: 1000))
    }

    func testMalformedRangeIsIgnored() throws {
        XCTAssertNil(try XCTUnwrap(request(range: "characters=0-10")).byteRange(totalSize: 1000))
        XCTAssertNil(try XCTUnwrap(request(range: "bytes=abc-def")).byteRange(totalSize: 1000))
    }
}

final class DNSResolverTests: XCTestCase {

    func testLocalhostResolvesToLoopback() async throws {
        let resolution = try await DNSResolver.resolveAsync(hostname: "localhost")
        XCTAssertTrue(resolution.resolvesToLoopback,
                      "localhost resolved to \(resolution.addresses)")
        XCTAssertTrue(resolution.nonLoopbackAddresses.isEmpty)
    }

    func testUnresolvableHostnameThrows() async {
        do {
            _ = try await DNSResolver.resolveAsync(
                hostname: "rubidium-nonexistent-\(UUID().uuidString).invalid")
            XCTFail("Expected resolution to fail for a .invalid hostname.")
        } catch {
            // Expected.
        }
    }
}

// MARK: - When the certificate is made again

@MainActor
final class TLSIdentityStoreRefreshTests: XCTestCase {

    private func store(generation: Int, expiresInDays: Double) -> TLSIdentityStore {
        let defaults = UserDefaults(suiteName: "refresh-\(UUID().uuidString)")!
        defaults.set("localhost", forKey: "install.tls.commonName")
        defaults.set(generation, forKey: "install.tls.generation")
        defaults.set(Date().addingTimeInterval(86_400 * expiresInDays), forKey: "install.tls.expiresAt")
        return TLSIdentityStore(defaults: defaults)
    }

    func testAGoodCertificateIsLeftAlone() {
        XCTAssertFalse(store(generation: 4, expiresInDays: 200).needsRefresh)
    }

    func testACertificateNearingExpiryIsMadeAgain() {
        XCTAssertTrue(store(generation: 4, expiresInDays: 10).needsRefresh)
    }

    /// Everything from before the local authority was a shared public certificate
    /// that has since been revoked. It is valid for months, so expiry would never say so.
    func testAnEarlierGenerationIsReplacedOnce() {
        XCTAssertTrue(store(generation: 3, expiresInDays: 200).needsRefresh)
    }

    func testNothingStoredNeedsOne() {
        XCTAssertTrue(TLSIdentityStore(defaults: UserDefaults(suiteName: "refresh-\(UUID().uuidString)")!).needsRefresh)
    }
}

// MARK: - Semi Local

final class SemiLocalInstallTests: XCTestCase {

    /// Feather's link, step for step: encode the service URL once as a query,
    /// then again so that nothing in it - the percent signs included - is
    /// disturbed by being a parameter of another URL.
    func testExternalInstallURLIsEncodedTwiceAsFeatherDoesIt() throws {
        let ipa = try XCTUnwrap(URL(string: "http://192.168.1.5:5000/abc.ipa"))
        let endpoint = try XCTUnwrap(URL(string: "https://manifest.example.test/genPlist"))
        let url = try XCTUnwrap(ManifestBuilder.externalInstallURL(
            endpoint: endpoint, bundleIdentifier: "com.example.app", name: "My App",
            version: "1.2", ipaURL: ipa))

        let service = "https://manifest.example.test/genPlist?bundleid=com.example.app&name=My App"
                    + "&version=1.2&fetchurl=http://192.168.1.5:5000/abc.ipa"
        let once = try XCTUnwrap(service.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let twice = try XCTUnwrap(once.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertEqual(url.absoluteString,
                       "itms-services://?action=download-manifest&url=\(twice)")

        // One layer comes off when iOS reads the link, leaving the once-encoded
        // service URL it fetches - with the IPA address intact inside it.
        let components = try XCTUnwrap(URLComponents(string: url.absoluteString))
        let fetched = try XCTUnwrap(components.queryItems?.first { $0.name == "url" }?.value)
        XCTAssertTrue(fetched.hasPrefix("https://manifest.example.test/genPlist?bundleid=com.example.app"))
        XCTAssertTrue(fetched.contains("name=My%20App"))
        XCTAssertTrue(fetched.contains("fetchurl=http://192.168.1.5:5000/abc.ipa"))
    }

    /// A title with a query delimiter in it must reach the service as that
    /// title, not as a second parameter and not still percent-escaped.
    func testExternalInstallURLKeepsAnAmpersandInsideTheTitle() throws {
        let ipa = try XCTUnwrap(URL(string: "http://192.168.1.5:5000/abc.ipa"))
        let endpoint = try XCTUnwrap(URL(string: "https://manifest.example.test/genPlist"))
        let url = try XCTUnwrap(ManifestBuilder.externalInstallURL(
            endpoint: endpoint, bundleIdentifier: "com.example.app", name: "Tom & Jerry = 100%",
            version: "1.2", ipaURL: ipa))

        // iOS undoes one layer, then the service parses the query it was sent.
        let outer = try XCTUnwrap(URLComponents(string: url.absoluteString))
        let fetched = try XCTUnwrap(outer.queryItems?.first { $0.name == "url" }?.value)
        let service = try XCTUnwrap(URLComponents(string: fetched))
        XCTAssertEqual(service.queryItems?.map(\.name), ["bundleid", "name", "version", "fetchurl"])
        XCTAssertEqual(service.queryItems?.first { $0.name == "name" }?.value, "Tom & Jerry = 100%")
    }

    func testAnEndpointMustBeAnHTTPSAddressWithAHost() {
        XCTAssertNotNil(InstallMethod.endpoint(from: "https://manifest.example.test/genPlist"))
        XCTAssertNotNil(InstallMethod.endpoint(from: "  https://manifest.example.test/genPlist \n"))
        XCTAssertNil(InstallMethod.endpoint(from: "http://manifest.example.test/genPlist"),
                     "iOS will not fetch a manifest over plain HTTP")
        XCTAssertNil(InstallMethod.endpoint(from: ""))
        XCTAssertNil(InstallMethod.endpoint(from: nil))
        XCTAssertNil(InstallMethod.endpoint(from: "https://"))
        XCTAssertNil(InstallMethod.endpoint(from: "not a url"))
    }

    /// Nothing is contacted until an endpoint is chosen: there is no default.
    @MainActor
    func testSemiLocalWithoutAnEndpointRefusesToStart() async throws {
        let defaults = UserDefaults.standard
        defaults.set(InstallMethod.semiLocal.rawValue, forKey: InstallMethod.defaultsKey)
        defaults.removeObject(forKey: InstallMethod.manifestEndpointKey)
        defer { defaults.removeObject(forKey: InstallMethod.defaultsKey) }

        let coordinator = InstallCoordinator()
        do {
            _ = try await coordinator.startServing(
                ipa: URL(fileURLWithPath: "/dev/null"), bundleIdentifier: "com.example.app",
                version: "1", title: "App",
                tls: TLSIdentityStore(defaults: UserDefaults(suiteName: "endpoint-\(UUID().uuidString)")!),
                job: InstallJob(displayName: "App"))
            XCTFail("an install must not start without a manifest endpoint")
        } catch LocalServerError.manifestEndpointMissing {
            // Expected.
        }
        XCTAssertFalse(coordinator.isServing, "no server may be left running")
    }

    func testTheInstallPageIsARedirectToTheLink() throws {
        let link = try XCTUnwrap(URL(string: "itms-services://?action=download-manifest&url=x"))
        let html = String(decoding: ManifestBuilder.installPage(redirectingTo: link), as: UTF8.self)
        XCTAssertTrue(html.contains("window.location=\"itms-services://?action=download-manifest&url=x\""))
    }

    func testFullyLocalIsTheDefault() {
        UserDefaults.standard.removeObject(forKey: InstallMethod.defaultsKey)
        XCTAssertEqual(InstallMethod.current, .fullyLocal)
    }

    func testLoopbackCanBeForced() {
        XCTAssertEqual(LocalAddress.forInstall(loopbackOnly: true), "127.0.0.1")
        // Otherwise a real address or the loopback fallback - never empty.
        XCTAssertFalse(LocalAddress.forInstall(loopbackOnly: false).isEmpty)
    }
}

/// What an install that never started says, which is how somebody finds out their
/// phone cannot reach itself over loopback.
@MainActor
final class NeverStartedMessageTests: XCTestCase {

    func testFullyLocalOnTheNetworkAddressDoesNotBlameLoopback() {
        let message = InstallCoordinator.neverStartedMessage(method: .fullyLocal, usesLoopback: false)
        XCTAssertFalse(message.contains("127.0.0.1"))
        XCTAssertTrue(message.contains("network address"))
        XCTAssertTrue(message.contains("Semi Local"))
    }

    func testFullyLocalPointsAtLoopbackAndSemiLocal() {
        let message = InstallCoordinator.neverStartedMessage(method: .fullyLocal, usesLoopback: true)
        XCTAssertTrue(message.contains("127.0.0.1"))
        XCTAssertTrue(message.contains("Semi Local"))
        XCTAssertFalse(message.contains("certificate"), "this is not a certificate problem")
    }

    func testSemiLocalOnLoopbackSaysToTurnItOff() {
        let message = InstallCoordinator.neverStartedMessage(method: .semiLocal, usesLoopback: true)
        XCTAssertTrue(message.contains("Use 127.0.0.1"))
        XCTAssertTrue(message.contains("Turn it off"))
    }

    func testSemiLocalOnTheNetworkAddressDoesNotBlameLoopback() {
        let message = InstallCoordinator.neverStartedMessage(method: .semiLocal, usesLoopback: false)
        XCTAssertFalse(message.contains("127.0.0.1"))
    }
}


/// Without this key iOS cannot ask for Local Network access, and connections to
/// this device's own network address are refused with "No route to host".
final class LocalNetworkDeclarationTests: XCTestCase {

    func testTheAppDeclaresWhyItUsesTheLocalNetwork() throws {
        let info = try XCTUnwrap(Bundle(for: InstallCoordinator.self).infoDictionary)
        let reason = info["NSLocalNetworkUsageDescription"] as? String
        XCTAssertFalse(reason?.isEmpty ?? true)
    }
}
