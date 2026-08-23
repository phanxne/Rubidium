//
//  SigningOptionsTests.swift
//  CrucibleTests
//
//  The option model's two jobs: turning into a zsign command line, and
//  surviving a round trip through JSON.
//

import XCTest
@testable import Crucible

final class SigningArgumentTests: XCTestCase {

    private let appDirectory = URL(fileURLWithPath: "/tmp/Payload/Example.app")
    private let key = URL(fileURLWithPath: "/tmp/identity.p12")
    private let certificate = URL(fileURLWithPath: "/tmp/certificate.cer")
    private let profile = URL(fileURLWithPath: "/tmp/profile.mobileprovision")

    private func arguments(_ options: SigningOptions,
                           certificate: URL? = nil,
                           bundleID: String? = nil,
                           displayName: String? = nil,
                           dylibs: [URL] = []) -> [String] {
        options.zsignArguments(appDirectory: appDirectory,
                               key: key,
                               certificate: certificate,
                               password: "hunter2",
                               profile: profile,
                               resolvedBundleID: bundleID,
                               resolvedDisplayName: displayName,
                               injectedDylibs: dylibs)
    }

    /// The certificate, password, profile and target path are the four things
    /// zsign cannot run without.
    func testAlwaysPassesCertificateMaterialAndTarget() {
        let argv = arguments(.default)

        XCTAssertEqual(argv[0], "-k")
        XCTAssertEqual(argv[1], key.path)
        XCTAssertTrue(argv.contains("-m"))
        XCTAssertTrue(argv.contains(profile.path))
        XCTAssertEqual(argv.last, appDirectory.path,
                       "The path to sign must be the final positional argument.")
    }

    /// A bare private key is a complete identity: zsign pairs it against the
    /// profile's DeveloperCertificates, so `-c` must not be invented here.
    func testOmitsCertificateFlagWhenTheIdentityCarriesItsOwn() {
        XCTAssertFalse(arguments(.default).contains("-c"))
    }

    func testPassesTheCertificateFileWhenOneWasStagedSeparately() {
        let argv = arguments(.default, certificate: certificate)

        guard let index = argv.firstIndex(of: "-c") else {
            return XCTFail("Expected -c when a certificate file was staged.")
        }
        XCTAssertEqual(argv[index + 1], certificate.path)
    }

    func testOmitsIdentityFlagsWhenNothingIsBeingChanged() {
        let argv = arguments(.default)
        XCTAssertFalse(argv.contains("-b"))
        XCTAssertFalse(argv.contains("-n"))
        XCTAssertFalse(argv.contains("-r"))
    }

    func testEmptyIdentityStringsAreTreatedAsAbsent() {
        var options = SigningOptions.default
        options.bundleVersion = ""
        let argv = arguments(options, bundleID: "", displayName: "")

        XCTAssertFalse(argv.contains("-b"))
        XCTAssertFalse(argv.contains("-n"))
        XCTAssertFalse(argv.contains("-r"))
    }

    func testMapsToggleFlags() {
        var options = SigningOptions.default
        options.enableFileSharing = true
        options.removeProvisioningProfile = true
        options.removeAppExtensions = true
        options.removeWatchApp = true
        options.removeSupportedDevices = true
        options.adhocSign = true
        options.sha256Only = true
        options.verboseLogging = true

        let argv = arguments(options)
        for flag in ["-S", "-R", "-E", "-W", "-U", "-a", "-2", "-d"] {
            XCTAssertTrue(argv.contains(flag), "Expected \(flag)")
        }
    }

    /// The Info.plist options are applied by IPAMutator before zsign runs and
    /// must not leak into the command line as invented flags.
    func testPlistOnlyOptionsProduceNoFlags() {
        var options = SigningOptions.default
        options.enableProMotion = true
        options.enableGameMode = true
        options.enableIPadFullscreen = true
        options.enableLiquidGlass = true
        options.removeURLSchemes = true
        options.removeATSRestrictions = true
        options.removeMetadataJunk = true
        options.forceLocalize = true
        options.forcedInterfaceStyle = .dark

        XCTAssertEqual(arguments(options), arguments(.default))
    }

    func testInjectsEachDylibSeparately() {
        var options = SigningOptions.default
        options.injectWeakly = true
        options.injectIntoExtensions = true

        let dylibs = [URL(fileURLWithPath: "/tmp/a.dylib"),
                      URL(fileURLWithPath: "/tmp/b.dylib")]
        let argv = arguments(options, dylibs: dylibs)

        XCTAssertEqual(argv.filter { $0 == "-l" }.count, 2)
        XCTAssertTrue(argv.contains("/tmp/a.dylib"))
        XCTAssertTrue(argv.contains("/tmp/b.dylib"))
        XCTAssertTrue(argv.contains("-w"))
        XCTAssertTrue(argv.contains("-P"))
    }

    /// -w without a dylib is meaningless and older zsign builds reject it.
    func testWeakFlagIsOmittedWithoutDylibs() {
        var options = SigningOptions.default
        options.injectWeakly = true
        XCTAssertFalse(arguments(options).contains("-w"))
    }

    func testRemovesNamedDylibs() {
        var options = SigningOptions.default
        options.removedDylibNames = ["libsubstrate.dylib", ""]

        let argv = arguments(options)
        XCTAssertEqual(argv.filter { $0 == "-D" }.count, 1,
                       "Blank entries must not become empty -D flags.")
        XCTAssertTrue(argv.contains("libsubstrate.dylib"))
    }

    /// The log is shown to the user and exported to a file; the password must
    /// not be in either.
    func testRedactsThePassword() {
        let argv = arguments(.default)
        let redacted = SigningOptions.default.redactedArguments(argv)

        XCTAssertFalse(redacted.contains("hunter2"))
        XCTAssertEqual(redacted.count, argv.count)
        XCTAssertEqual(redacted.last, appDirectory.path)
    }
}

final class SigningOptionsCodingTests: XCTestCase {

    func testRoundTripsThroughJSON() throws {
        var options = SigningOptions.default
        options.bundleIdentifier = "com.example.app"
        options.enableProMotion = true
        options.minimumOSVersion = "14.0"
        options.injectedTweakIDs = [UUID(), UUID()]
        options.removedPlistKeys = ["LSApplicationQueriesSchemes"]
        options.plistOverrides = [
            PlistOverride(key: "UIRequiresFullScreen", type: .boolean, value: "true")
        ]

        let data = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(SigningOptions.self, from: data)

        XCTAssertEqual(decoded, options)
    }

    /// Options are persisted as defaults, presets and per-app overrides, so an
    /// older file missing a newly added key must still decode.
    func testDecodesFromAnEmptyObject() throws {
        let decoded = try JSONDecoder().decode(SigningOptions.self,
                                               from: Data("{}".utf8))
        XCTAssertEqual(decoded, .default)
    }
}

final class PlistOverrideTests: XCTestCase {

    func testBooleanAccepatableSpellings() {
        for text in ["true", "TRUE", "yes", "1"] {
            let override = PlistOverride(key: "K", type: .boolean, value: text)
            XCTAssertEqual(override.plistValue as? Bool, true, "\(text) should be true")
        }
        for text in ["false", "No", "0"] {
            let override = PlistOverride(key: "K", type: .boolean, value: text)
            XCTAssertEqual(override.plistValue as? Bool, false, "\(text) should be false")
        }
    }

    /// A boolean key set to the string "true" is silently ignored by iOS, which
    /// is why the type is explicit and unparseable input is refused.
    func testUnparseableBooleanIsRejectedRatherThanCoerced() {
        let override = PlistOverride(key: "K", type: .boolean, value: "maybe")
        XCTAssertNil(override.plistValue)
    }

    func testIntegerParsing() {
        XCTAssertEqual(PlistOverride(key: "K", type: .integer, value: " 42 ").plistValue as? Int, 42)
        XCTAssertNil(PlistOverride(key: "K", type: .integer, value: "4.2").plistValue)
    }

    func testStringPassesThroughUnchanged() {
        let override = PlistOverride(key: "K", type: .string, value: "true")
        XCTAssertEqual(override.plistValue as? String, "true")
    }

    func testBlankKeyIsIncomplete() {
        XCTAssertFalse(PlistOverride(key: "   ", type: .string, value: "x").isComplete)
        XCTAssertTrue(PlistOverride(key: "K", type: .string, value: "").isComplete)
    }
}

final class EntitlementComparisonTests: XCTestCase {

    func testClassifiesEveryKey() {
        let profile: [String: Any] = [
            "application-identifier": "ABC.com.example.app",
            "aps-environment": "production",
            "com.apple.security.application-groups": ["group.com.example"]
        ]
        let custom: [String: Any] = [
            "application-identifier": "ABC.com.example.app",
            "aps-environment": "development",
            "com.apple.developer.healthkit": true
        ]

        let comparison = EntitlementComparison(profile: profile, custom: custom)

        XCTAssertEqual(comparison.identical, ["application-identifier"])
        XCTAssertEqual(comparison.changed, ["aps-environment"])
        XCTAssertEqual(comparison.removed, ["com.apple.security.application-groups"])
        XCTAssertEqual(comparison.added, ["com.apple.developer.healthkit"])
    }

    func testDescribesNestedValuesStably() {
        let value: [String: Any] = ["b": 2, "a": ["x", "y"]]
        XCTAssertEqual(EntitlementComparison.describe(value), "{a: [x, y], b: 2}")
    }

    func testAbsentValueIsLabelled() {
        XCTAssertEqual(EntitlementComparison.describe(nil), "(absent)")
    }
}
