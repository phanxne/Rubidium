//
//  UpdateCheckerTests.swift
//  RubidiumTests
//

import XCTest
@testable import Rubidium

final class UpdateCheckerTests: XCTestCase {

    // MARK: Fixtures

    private func version(_ number: String, minOS: String? = nil) -> AltAppVersion {
        AltAppVersion(version: number,
                      date: nil,
                      downloadURL: URL(string: "https://example.test/\(number).ipa")!,
                      size: 1_000,
                      minOSVersion: minOS)
    }

    private func build(name: String,
                       bundleIdentifier: String = "com.example.app",
                       source: String = "Repo A",
                       versions: [AltAppVersion]) -> BrowseApp {
        var app = AltApp(name: name, bundleIdentifier: bundleIdentifier)
        app.versions = versions
        return BrowseApp(app: app,
                         sourceID: UUID(),
                         sourceName: source,
                         rowID: UUID())
    }

    private func installed(name: String = "Mod A",
                           bundleIdentifier: String = "com.example.app",
                           version: String?,
                           source: String? = "Repo A") -> InstalledApp {
        InstalledApp(id: UUID(),
                     bundleIdentifier: bundleIdentifier,
                     displayName: name,
                     version: version,
                     installedAt: Date(timeIntervalSince1970: 0),
                     sourceName: source,
                     certificateID: nil,
                     libraryItemID: nil)
    }

    // MARK: Version comparison

    func testNewerVersionIsOffered() {
        let updates = UpdateChecker.updates(
            installed: [installed(version: "1.0")],
            catalog: [build(name: "Mod A", versions: [version("1.1")])])

        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.newVersion.version, "1.1")
    }

    func testSameVersionIsNotAnUpdate() {
        let updates = UpdateChecker.updates(
            installed: [installed(version: "1.1")],
            catalog: [build(name: "Mod A", versions: [version("1.1")])])

        XCTAssertTrue(updates.isEmpty)
    }

    func testOlderRepositoryBuildIsNotAnUpdate() {
        let updates = UpdateChecker.updates(
            installed: [installed(version: "2.0")],
            catalog: [build(name: "Mod A", versions: [version("1.9")])])

        XCTAssertTrue(updates.isEmpty)
    }

    /// Plain string ordering would put "1.9" above "1.10".
    func testVersionsCompareNumericallyNotLexically() {
        let updates = UpdateChecker.updates(
            installed: [installed(version: "1.9")],
            catalog: [build(name: "Mod A", versions: [version("1.10")])])

        XCTAssertEqual(updates.first?.newVersion.version, "1.10")
    }

    func testInstallWithoutRecordedVersionIsNeverOffered() {
        let updates = UpdateChecker.updates(
            installed: [installed(version: nil)],
            catalog: [build(name: "Mod A", versions: [version("9.9")])])

        XCTAssertTrue(updates.isEmpty)
    }

    // MARK: Identity

    /// The whole hazard this type exists to avoid: a bundle identifier shared
    /// by many mods must not let one mod masquerade as an update to another.
    func testDifferentModOnSameBundleIdentifierIsNotAnUpdate() {
        let updates = UpdateChecker.updates(
            installed: [installed(name: "Mod A", version: "1.0")],
            catalog: [build(name: "Mod A", versions: [version("1.0")]),
                      build(name: "Mod B", versions: [version("5.0")])])

        XCTAssertTrue(updates.isEmpty, "Mod B is a different app, not a newer Mod A")
    }

    func testUpdateComesFromTheSameModWhenOthersShareTheBundleIdentifier() {
        let updates = UpdateChecker.updates(
            installed: [installed(name: "Mod A", version: "1.0")],
            catalog: [build(name: "Mod A", versions: [version("1.2")]),
                      build(name: "Mod B", versions: [version("9.0")])])

        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.build.app.name, "Mod A")
        XCTAssertEqual(updates.first?.newVersion.version, "1.2")
    }

    func testUpdateStaysWithinTheRepositoryItWasInstalledFrom() {
        let updates = UpdateChecker.updates(
            installed: [installed(name: "Mod A", version: "1.0", source: "Repo A")],
            catalog: [build(name: "Mod A", source: "Repo A", versions: [version("1.1")]),
                      build(name: "Mod A", source: "Repo B", versions: [version("8.0")])])

        XCTAssertEqual(updates.first?.build.sourceName, "Repo A")
        XCTAssertEqual(updates.first?.newVersion.version, "1.1")
    }

    /// Regression: a deduped catalogue can contain *only* a rival mod, and the
    /// checker used to fall back to offering it. Installed
    /// "IGRocketRegram_1.0-b7_338.0.0" was offered plain "Instagram" 445.0.0 as
    /// an update - a silent swap to a different curator's build.
    func testNoUpdateWhenOnlyADifferentModCarriesTheBundleIdentifier() {
        let updates = UpdateChecker.updates(
            installed: [installed(name: "IGRocketRegram_1.0-b7_338.0.0",
                                  bundleIdentifier: "com.burbn.instagram",
                                  version: "337.0.0")],
            catalog: [build(name: "Instagram",
                            bundleIdentifier: "com.burbn.instagram",
                            versions: [version("445.0.0")])])

        XCTAssertTrue(updates.isEmpty,
                      "A different mod is not an update, even when it is the only build listed")
    }

    /// Older install records predate the source name being stored; refusing to
    /// ever update those would be worse than matching on the bundle alone.
    func testInstallWithoutSourceStillMatchesByListingName() {
        let updates = UpdateChecker.updates(
            installed: [installed(name: "Mod A", version: "1.0", source: nil)],
            catalog: [build(name: "Mod A", source: "Repo B", versions: [version("1.4")])])

        XCTAssertEqual(updates.first?.newVersion.version, "1.4")
    }

    // MARK: Compatibility

    func testIncompatibleBuildIsNotOfferedAsAnUpdate() {
        let unreachable = version("3.0", minOS: "99.0")
        let updates = UpdateChecker.updates(
            installed: [installed(version: "1.0")],
            catalog: [build(name: "Mod A", versions: [unreachable])])

        XCTAssertTrue(updates.isEmpty,
                      "An update the device cannot run is not an actionable update")
    }

    func testNewerIncompatibleBuildFallsBackToTheNewestRunnableOne() {
        var runnable = version("2.0")
        runnable.date = nil
        let unreachable = version("3.0", minOS: "99.0")

        let updates = UpdateChecker.updates(
            installed: [installed(version: "1.0")],
            catalog: [build(name: "Mod A", versions: [unreachable, runnable])])

        XCTAssertEqual(updates.first?.newVersion.version, "2.0")
    }

    // MARK: Ordering

    func testUpdatesAreSortedNewestReleaseFirst() {
        var old = version("2.0")
        old.date = Date(timeIntervalSince1970: 1_000)
        var new = version("2.0")
        new.date = Date(timeIntervalSince1970: 9_000)

        let updates = UpdateChecker.updates(
            installed: [installed(name: "Old", bundleIdentifier: "com.example.old", version: "1.0"),
                        installed(name: "New", bundleIdentifier: "com.example.new", version: "1.0")],
            catalog: [build(name: "Old", bundleIdentifier: "com.example.old", versions: [old]),
                      build(name: "New", bundleIdentifier: "com.example.new", versions: [new])])

        XCTAssertEqual(updates.map(\.build.app.name), ["New", "Old"])
    }
}

final class UpdateCertificateChoiceTests: XCTestCase {

    private func cert(_ name: String, isDefault: Bool = false,
                      expires: Date? = Date().addingTimeInterval(86_400 * 200)) -> StoredCertificate {
        StoredCertificate(id: UUID(), name: name, teamIdentifier: nil, appIdentifier: nil,
                          expirationDate: expires, createdAt: Date(), keychainAccount: "account",
                          format: .pkcs12, profileFilename: "p.mobileprovision",
                          provisionedDeviceCount: 1, entitlementKeys: [], isDefault: isDefault)
    }

    private func app(certificateID: UUID?) -> InstalledApp {
        InstalledApp(id: UUID(), bundleIdentifier: "com.x.y", displayName: "Y", version: "1",
                     installedAt: Date(), firstInstalledAt: Date(), sourceName: nil,
                     certificateID: certificateID, libraryItemID: nil, confirmedAt: nil)
    }

    func testUsesTheCertificateTheAppWasInstalledWith() {
        let a = cert("A", isDefault: true), b = cert("B")
        XCTAssertEqual(InstalledTab.usableCertificate(for: app(certificateID: b.id), in: [a, b])?.id, b.id)
    }

    func testFallsBackToDefaultWhenTheOldCertificateIsGone() {
        let a = cert("A", isDefault: true)
        XCTAssertEqual(InstalledTab.usableCertificate(for: app(certificateID: UUID()), in: [a])?.id, a.id)
    }

    func testNeverPicksAnExpiredCertificate() {
        let expired = cert("Old", isDefault: true, expires: Date().addingTimeInterval(-86_400))
        XCTAssertNil(InstalledTab.usableCertificate(for: app(certificateID: expired.id), in: [expired]))
    }
}
