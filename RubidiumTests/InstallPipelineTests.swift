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

// MARK: - When to give up the public certificate

final class PackDecisionTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let later = Date(timeIntervalSince1970: 1_900_000_000)
    private let earlier = Date(timeIntervalSince1970: 1_700_000_000)

    func testAUsablePackIsUsed() {
        XCTAssertEqual(BackloopProvisioner.decide(trustedFailure: nil, expiry: later, now: now),
                       .useTrusted)
    }

    /// The case that stranded devices on the self-signed certificate: one bad
    /// moment on the network. It must be retried, never turned into a fallback.
    func testATransientFailureIsNotAReasonToFallBack() {
        for error in [BackloopError.downloadFailed("The request timed out."),
                      BackloopError.downloadFailed("HTTP 503"),
                      BackloopError.downloadFailed("HTTP 429")] {
            XCTAssertEqual(BackloopProvisioner.decide(trustedFailure: error, expiry: nil, now: now),
                           .fail, "\(error)")
        }
    }

    func testAnErrorThatIsNotOursIsNotAReasonToFallBack() {
        XCTAssertEqual(BackloopProvisioner.decide(trustedFailure: URLError(.notConnectedToInternet),
                                                  expiry: nil, now: now),
                       .fail)
    }

    func testAPackThatIsGoneOrNonsenseDoesFallBack() {
        for error in [BackloopError.gone("HTTP 404"), BackloopError.malformedResponse,
                      BackloopError.conversionFailed(1)] {
            guard case .fallBack(let reason) = BackloopProvisioner.decide(trustedFailure: error,
                                                                          expiry: nil, now: now)
            else { return XCTFail("\(error) should fall back") }
            XCTAssertFalse(reason.isEmpty)
        }
    }

    func testAnExpiredPackFallsBackAndSaysWhen() {
        guard case .fallBack(let reason) = BackloopProvisioner.decide(trustedFailure: nil,
                                                                      expiry: earlier, now: now)
        else { return XCTFail("an expired pack should fall back") }
        XCTAssertTrue(reason.contains("expired"))
    }
}

@MainActor
final class TLSIdentityStoreRefreshTests: XCTestCase {

    private func store(publiclyTrusted: Bool, importedHoursAgo: Double) -> TLSIdentityStore {
        let defaults = UserDefaults(suiteName: "refresh-\(UUID().uuidString)")!
        defaults.set("rubidium.backloop.dev", forKey: "install.tls.commonName")
        defaults.set(3, forKey: "install.tls.generation")
        defaults.set(Date().addingTimeInterval(86_400 * 365), forKey: "install.tls.expiresAt")
        defaults.set(Date().addingTimeInterval(-importedHoursAgo * 3_600), forKey: "install.tls.importedAt")
        defaults.set(publiclyTrusted, forKey: "install.tls.publiclyTrusted")
        return TLSIdentityStore(defaults: defaults)
    }

    func testAGoodPublicCertificateIsLeftAlone() {
        XCTAssertFalse(store(publiclyTrusted: true, importedHoursAgo: 500).needsRefresh)
    }

    /// A fallback is only a stopgap: it is looked at again after an hour so one
    /// failure cannot strand a device on it for the ten years it is valid.
    func testAFreshFallbackIsKeptBriefly() {
        XCTAssertFalse(store(publiclyTrusted: false, importedHoursAgo: 0.2).needsRefresh)
    }

    func testAnOldFallbackIsRecheckedForThePublicOne() {
        XCTAssertTrue(store(publiclyTrusted: false, importedHoursAgo: 2).needsRefresh)
    }

    func testAnEarlierGenerationIsRefetchedOnce() {
        let defaults = UserDefaults(suiteName: "refresh-\(UUID().uuidString)")!
        defaults.set("rubidium.backloop.dev", forKey: "install.tls.commonName")
        defaults.set(2, forKey: "install.tls.generation")
        defaults.set(Date().addingTimeInterval(86_400 * 365), forKey: "install.tls.expiresAt")
        XCTAssertTrue(TLSIdentityStore(defaults: defaults).needsRefresh)
    }
}

// MARK: - Semi Local

final class SemiLocalInstallTests: XCTestCase {

    /// Feather's link, step for step: encode the service URL once as a query,
    /// then again so that nothing in it - the percent signs included - is
    /// disturbed by being a parameter of another URL.
    func testExternalInstallURLIsEncodedTwiceAsFeatherDoesIt() throws {
        let ipa = try XCTUnwrap(URL(string: "http://192.168.1.5:5000/abc.ipa"))
        let url = try XCTUnwrap(ManifestBuilder.externalInstallURL(
            bundleIdentifier: "com.example.app", name: "My App", version: "1.2", ipaURL: ipa))

        let service = "https://api.palera.in/genPlist?bundleid=com.example.app&name=My App"
                    + "&version=1.2&fetchurl=http://192.168.1.5:5000/abc.ipa"
        let once = try XCTUnwrap(service.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let twice = try XCTUnwrap(once.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertEqual(url.absoluteString,
                       "itms-services://?action=download-manifest&url=\(twice)")

        // One layer comes off when iOS reads the link, leaving the once-encoded
        // service URL it fetches - with the IPA address intact inside it.
        let components = try XCTUnwrap(URLComponents(string: url.absoluteString))
        let fetched = try XCTUnwrap(components.queryItems?.first { $0.name == "url" }?.value)
        XCTAssertTrue(fetched.hasPrefix("https://api.palera.in/genPlist?bundleid=com.example.app"))
        XCTAssertTrue(fetched.contains("name=My%20App"))
        XCTAssertTrue(fetched.contains("fetchurl=http://192.168.1.5:5000/abc.ipa"))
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

