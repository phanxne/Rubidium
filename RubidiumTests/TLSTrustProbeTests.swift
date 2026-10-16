//
//  TLSTrustProbeTests.swift
//  RubidiumTests
//
//  The probe's job is to answer, not to hang. Both of these guard the part that
//  is easy to get wrong: a connection that never reaches `.ready` has to resolve
//  as a failure, through whichever of the two racing paths gets there first.
//

import XCTest
import Network
import SwiftUI
import UIKit
@testable import Rubidium

final class TLSTrustProbeTests: XCTestCase {

    /// Nothing is listening, so the connection is refused. The probe must come
    /// back with that rather than sitting on the continuation - an install
    /// blocked behind a probe that never returns is worse than the silent
    /// failure this exists to replace.
    func testRefusedConnectionFails() async throws {
        // Port 1 on loopback: privileged, and nothing binds it in a test run.
        let result = await TLSTrustProbe.verify(hostname: "127.0.0.1", port: 1, timeout: 5)

        switch result {
        case .success:
            XCTFail("A handshake against a closed port must not report success.")
        case .failure:
            break
        }
    }

    /// A hostname that does not resolve cannot produce a handshake either way.
    func testUnresolvableHostFails() async throws {
        let host = "no-such-host.\(UUID().uuidString).invalid"
        let result = await TLSTrustProbe.verify(hostname: host, port: 443, timeout: 5)

        switch result {
        case .success:
            XCTFail("A handshake against an unresolvable host must not report success.")
        case .failure:
            break
        }
    }

    /// The advice is the only thing the user sees when this fires, and the step
    /// people miss is the second one. Both have to be in it, along with the
    /// hostname, so "check the certificate covers it" is actionable.
    func testAdviceNamesBothTrustStepsAndTheHostname() {
        let advice = TLSTrustProbe.trustAdvice(hostname: "localhost")

        XCTAssertTrue(advice.contains("localhost"))
        XCTAssertTrue(advice.contains("Certificate Trust Settings"))
        XCTAssertTrue(advice.contains("Settings › Installation"))
    }
}

/// What counts as the device refusing the certificate. Getting this wrong in
/// either direction is costly: too wide and a connection hiccup blocks an
/// install and blames the certificate; too narrow and a real refusal goes
/// ahead and fails silently.
final class TrustFailureClassificationTests: XCTestCase {

    func testACertificateRejectionIsATrustFailure() {
        XCTAssertTrue(TLSTrustProbe.isTrustFailure(NWError.tls(-9807)))
        // errSSLXCertChainInvalid: what a phone reports for a root nobody has trusted.
        XCTAssertTrue(TLSTrustProbe.isTrustFailure(NWError.tls(-9813)))
    }

    /// The exact error seen on a device, which was reported as an untrusted
    /// certificate.
    func testNetworkIsDownIsNotATrustFailure() {
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(NWError.posix(.ENETDOWN)))
    }

    func testOrdinaryConnectionProblemsAreNotTrustFailures() {
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(NWError.posix(.ECONNREFUSED)))
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(NWError.posix(.ENETUNREACH)))
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(NWError.posix(.ETIMEDOUT)))
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(TLSTrustProbe.ProbeError.timedOut))
        XCTAssertFalse(TLSTrustProbe.isTrustFailure(TLSTrustProbe.ProbeError.noPath("Network is down")))
    }
}

/// The sign path's identifier handling, after the profile-coverage rule that
/// used to rewrite identifiers was removed.
@MainActor
final class ResolvedBundleIdentifierTests: XCTestCase {

    private func mutator(_ configure: (inout SigningOptions) -> Void) -> IPAMutator {
        var options = SigningOptions()
        configure(&options)
        return IPAMutator(appDirectory: URL(fileURLWithPath: "/tmp/none.app"), options: options)
    }

    /// The common case now that the sheet prefills the app's own identifier:
    /// the requested value matches what is already there, so zsign is given
    /// nothing to rename.
    func testAnUnchangedIdentifierIsNotPassedThrough() {
        let mutator = mutator { $0.bundleIdentifier = "com.google.ios.youtube" }
        XCTAssertNil(mutator.resolvedBundleIdentifier(originalBundleID: "com.google.ios.youtube"))
    }

    func testADeliberateRenameIsPassedThrough() {
        let mutator = mutator { $0.bundleIdentifier = "com.example.second" }
        XCTAssertEqual(mutator.resolvedBundleIdentifier(originalBundleID: "com.google.ios.youtube"),
                       "com.example.second")
    }

    func testNoRequestedIdentifierLeavesTheOriginalAlone() {
        let mutator = mutator { _ in }
        XCTAssertNil(mutator.resolvedBundleIdentifier(originalBundleID: "com.google.ios.youtube"))
    }

    /// Randomisation still builds on the original, so a second copy installs
    /// alongside the first rather than replacing it.
    func testRandomisingStillDerivesFromTheOriginal() {
        let mutator = mutator { $0.randomizeBundleIdentifier = true }
        let resolved = mutator.resolvedBundleIdentifier(originalBundleID: "com.google.ios.youtube")
        XCTAssertNotNil(resolved)
        XCTAssertTrue(resolved!.hasPrefix("com.google.ios.youtube."))
        XCTAssertNotEqual(resolved, "com.google.ios.youtube")
    }
}

/// The readable band a sampled accent is pulled into.
///
/// This exists because the first version of that clamp worked on HSB
/// brightness, which is blind to hue: at one brightness, yellow and blue
/// differ by roughly thirteen times in luminance. Half the hue circle came
/// out illegible in light mode, and blue inverted in dark. The contract is a
/// ratio, so the test measures one.
final class AccentReadabilityTests: XCTestCase {

    /// WCAG relative luminance against a white or black page.
    private func contrastRatio(_ color: Color, against paper: Double) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        let channel = { (value: CGFloat) -> Double in
            let v = Double(value)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        return (max(luminance, paper) + 0.05) / (min(luminance, paper) + 0.05)
    }

    func testEveryHueIsLegibleInBothSchemes() {
        for (scheme, paper) in [(ColorScheme.light, 1.0), (ColorScheme.dark, 0.0)] {
            for contrast in [ColorSchemeContrast.standard, ColorSchemeContrast.increased] {
                let target = contrast == .increased ? 4.5 : 3.0
                for degrees in stride(from: 0, to: 360, by: 15) {
                    let sampled = Color(hue: Double(degrees) / 360,
                                        saturation: 0.92,
                                        brightness: 0.85)
                    let readable = AppAccentModifier.readable(sampled,
                                                              on: scheme,
                                                              contrast: contrast)
                    let ratio = contrastRatio(readable, against: paper)
                    // A hair of slack for the 0.02 brightness step.
                    XCTAssertGreaterThanOrEqual(
                        ratio, target - 0.05,
                        "hue \(degrees) in \(scheme), contrast \(contrast): \(ratio):1")
                }
            }
        }
    }

    /// A colour that already clears the bar keeps the artwork's own value, so
    /// this only darkens what has to be darkened.
    func testAnAlreadyLegibleColourIsLeftAlone() {
        let navy = Color(hue: 0.62, saturation: 0.9, brightness: 0.45)
        let readable = AppAccentModifier.readable(navy, on: .light)
        XCTAssertEqual(contrastRatio(readable, against: 1.0),
                       contrastRatio(navy, against: 1.0),
                       accuracy: 0.01)
    }

    /// A real server with a certificate the system does not trust must be reported as
    /// untrusted - not as "could not connect" - however the framework delivers it.
    func testAnUntrustedCertificateIsReportedAsATrustFailure() async throws {
        let server = LocalHTTPSServer(ports: .anyAvailable)
        defer { server.stop() }
        let root = try LocalCA.makeRoot()
        let leaf = try LocalCA.issueLeaf(from: root)
        let p12 = try LocalCA.makePKCS12(leaf: leaf, root: root, password: "pw")
        var items: CFArray?
        XCTAssertEqual(SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: "pw"] as CFDictionary, &items), errSecSuccess)
        let identity = try XCTUnwrap(((items as? [[String: Any]])?.first?[kSecImportItemIdentity as String]))
        let secIdentity = identity as! SecIdentity // swiftlint:disable:this force_cast
        let tlsIdentity = TLSIdentity(secIdentity: secIdentity, certificateChain: [], commonName: "localhost")
        let port = try await server.start(identity: tlsIdentity,
                                          payload: ServedPayload(manifest: Data(), ipaURL: URL(fileURLWithPath: "/dev/null"), ipaName: "n.ipa"))

        let started = Date()
        let result = await TLSTrustProbe.verify(hostname: "localhost", port: port)
        guard case .failure(let error) = result else { return XCTFail("an untrusted root was accepted") }
        XCTAssertTrue(TLSTrustProbe.isTrustFailure(error), "reported as \(error)")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "a refused certificate must not wait out a timeout")
    }
}
