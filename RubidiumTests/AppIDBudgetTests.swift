//
//  AppIDBudgetTests.swift
//  RubidiumTests
//
//  The two questions worth asking before a batch of signatures: can this
//  certificate's profile carry these apps, and is there any allowance left for
//  new identifiers.
//
//  Both are cheap to get subtly wrong and expensive to get wrong in practice.
//  A coverage rule that mis-reads a wildcard sends a dozen signatures through
//  that will never install; a budget that counts re-signs as new registrations
//  tells somebody they are out of allowance on the one day they most need to
//  use it.
//

import XCTest
@testable import Rubidium

private typealias LibraryItem = Rubidium.LibraryItem

@MainActor
final class CoverageTests: XCTestCase {

    private func certificate(appIdentifier: String?) -> StoredCertificate {
        StoredCertificate(id: UUID(),
                          name: "Test Cert",
                          teamIdentifier: "ABCDE12345",
                          appIdentifier: appIdentifier,
                          expirationDate: Date().addingTimeInterval(7 * 24 * 3600),
                          createdAt: Date(),
                          keychainAccount: "account",
                          format: .pkcs12,
                          profileFilename: "profile.mobileprovision",
                          provisionedDeviceCount: 1,
                          entitlementKeys: [],
                          isDefault: true)
    }

    // MARK: Patterns

    func testAWildcardProfileCoversAnything() {
        let cert = certificate(appIdentifier: "ABCDE12345.*")
        XCTAssertTrue(cert.isWildcardProfile)
        XCTAssertTrue(cert.covers(bundleIdentifier: "com.anything.at.all"))
        XCTAssertNil(cert.coverageProblem(for: "com.anything.at.all"))
    }

    func testAPrefixProfileCoversItsOwnRangeOnly() {
        let cert = certificate(appIdentifier: "ABCDE12345.com.team.*")
        XCTAssertTrue(cert.covers(bundleIdentifier: "com.team.app"))
        XCTAssertFalse(cert.covers(bundleIdentifier: "com.other.app"))
        XCTAssertEqual(cert.coverageProblem(for: "com.other.app"),
                       "com.other.app is outside the profile's com.team.* range.")
    }

    func testAnExactProfileCoversExactlyOneIdentifier() {
        let cert = certificate(appIdentifier: "ABCDE12345.com.team.app")
        XCTAssertTrue(cert.covers(bundleIdentifier: "com.team.app"))
        XCTAssertFalse(cert.covers(bundleIdentifier: "com.team.app2"))
        XCTAssertNotNil(cert.coverageProblem(for: "com.team.app2"))
    }

    func testACertificateWithNoProfileCoversNothing() {
        let cert = certificate(appIdentifier: nil)
        XCTAssertFalse(cert.covers(bundleIdentifier: "com.team.app"))
        XCTAssertEqual(cert.coverageProblem(for: "com.team.app"),
                       "Test Cert has no provisioning profile, so nothing signed with it "
                       + "will install.")
    }

    // MARK: Randomisation

    /// The case most likely to be missed: the identifier on screen is covered,
    /// and the one that gets signed is a level below it.
    func testRandomisingBreaksAnExactProfile() {
        let cert = certificate(appIdentifier: "ABCDE12345.com.team.app")
        XCTAssertNil(cert.coverageProblem(for: "com.team.app"))
        XCTAssertEqual(cert.coverageProblem(for: "com.team.app", randomised: true),
                       "Random Bundle ID adds to the identifier, and the profile covers "
                       + "com.team.app exactly. Turn it off, or sign with a wildcard profile.")
    }

    func testRandomisingIsFineUnderAWildcardOrPrefix() {
        XCTAssertNil(certificate(appIdentifier: "ABCDE12345.*")
            .coverageProblem(for: "com.anything", randomised: true))
        XCTAssertNil(certificate(appIdentifier: "ABCDE12345.com.team.*")
            .coverageProblem(for: "com.team.app", randomised: true))
    }
}

@MainActor
final class AppIDBudgetTests: XCTestCase {

    private func app(_ bundleIdentifier: String, firstInstalledDaysAgo: Double?) -> InstalledApp {
        InstalledApp(id: UUID(),
                     bundleIdentifier: bundleIdentifier,
                     displayName: "Example",
                     version: "1.0",
                     installedAt: Date(),
                     firstInstalledAt: firstInstalledDaysAgo.map {
                         Date().addingTimeInterval(-$0 * 24 * 3600)
                     },
                     sourceName: nil,
                     certificateID: nil,
                     libraryItemID: nil)
    }

    func testEachIdentifierInsideTheWindowCostsOne() {
        let budget = AppIDBudget.spent(on: [app("com.a", firstInstalledDaysAgo: 1),
                                            app("com.b", firstInstalledDaysAgo: 3)])
        XCTAssertEqual(budget.spent, 2)
        XCTAssertEqual(budget.remaining, 8)
        XCTAssertFalse(budget.isExhausted)
    }

    func testAnIdentifierOlderThanTheWindowCostsNothing() {
        let budget = AppIDBudget.spent(on: [app("com.a", firstInstalledDaysAgo: 8)])
        XCTAssertEqual(budget.spent, 0)
        XCTAssertNil(budget.nextFreesUp)
    }

    /// The reason the field exists. A rollover moves `installedAt` on every
    /// app; none of it registers a new App ID.
    func testARowWithNoFirstInstallDateIsTreatedAsOld() {
        let budget = AppIDBudget.spent(on: [app("com.a", firstInstalledDaysAgo: nil)])
        XCTAssertEqual(budget.spent, 0)
    }

    func testTheSameIdentifierTwiceIsStillOneAppID() {
        let budget = AppIDBudget.spent(on: [app("com.a", firstInstalledDaysAgo: 1),
                                            app("com.a", firstInstalledDaysAgo: 2)])
        XCTAssertEqual(budget.spent, 1)
    }

    func testTenIdentifiersExhaustTheAllowance() {
        let apps = (0..<10).map { app("com.app\($0)", firstInstalledDaysAgo: 1) }
        let budget = AppIDBudget.spent(on: apps)
        XCTAssertEqual(budget.spent, 10)
        XCTAssertEqual(budget.remaining, 0)
        XCTAssertTrue(budget.isExhausted)
    }

    func testRemainingNeverGoesNegative() {
        let apps = (0..<14).map { app("com.app\($0)", firstInstalledDaysAgo: 1) }
        XCTAssertEqual(AppIDBudget.spent(on: apps).remaining, 0)
    }

    /// Seven days after the oldest one landed, not after the newest.
    func testTheOldestIdentifierIsTheNextToFreeUp() {
        let now = Date()
        let budget = AppIDBudget.spent(on: [app("com.a", firstInstalledDaysAgo: 2),
                                            app("com.b", firstInstalledDaysAgo: 6)],
                                       now: now)
        let expected = now.addingTimeInterval(-6 * 24 * 3600)
            .addingTimeInterval(AppIDBudget.window)
        XCTAssertEqual(budget.nextFreesUp?.timeIntervalSince1970 ?? 0,
                       expected.timeIntervalSince1970,
                       accuracy: 1)
    }
}
