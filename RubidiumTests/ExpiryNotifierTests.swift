//
//  ExpiryNotifierTests.swift
//  RubidiumTests
//
//  The reminders are the only part of Rubidium that has to be right while
//  nobody is looking at it: by the time a missing one would be noticed, the
//  certificate it was about has already lapsed. So the scheduling is tested
//  against a fake centre rather than trusted.
//

import UserNotifications
import XCTest
@testable import Rubidium

@MainActor
final class ExpiryNotifierTests: XCTestCase {

    // MARK: Fake

    private final class FakeCenter: ExpiryNotificationScheduling, @unchecked Sendable {

        var status: UNAuthorizationStatus = .authorized
        var grantsAuthorization = true

        private(set) var added: [UNNotificationRequest] = []
        private(set) var removed: [String] = []
        /// What a later `pendingIdentifiers()` reports, i.e. the real centre's
        /// view after the adds and removes so far.
        var pending: [String] = []

        func authorizationStatus() async -> UNAuthorizationStatus { status }

        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
            grantsAuthorization
        }

        func pendingIdentifiers() async -> [String] { pending }

        func removePending(identifiers: [String]) {
            removed.append(contentsOf: identifiers)
            pending.removeAll { identifiers.contains($0) }
        }

        func add(_ request: UNNotificationRequest) async throws {
            added.append(request)
            pending.append(request.identifier)
        }
    }

    // MARK: Fixtures

    private func certificate(id: UUID = UUID(),
                             name: String = "Test Cert",
                             expiresIn interval: TimeInterval) -> StoredCertificate {
        StoredCertificate(id: id,
                          name: name,
                          teamIdentifier: "ABCDE12345",
                          appIdentifier: "ABCDE12345.com.example.app",
                          expirationDate: Date().addingTimeInterval(interval),
                          createdAt: Date(),
                          keychainAccount: "account",
                          format: .pkcs12,
                          profileFilename: "profile.mobileprovision",
                          provisionedDeviceCount: 1,
                          entitlementKeys: [],
                          isDefault: true)
    }

    private func app(certificateID: UUID?) -> InstalledApp {
        InstalledApp(id: UUID(),
                     bundleIdentifier: "com.example.app",
                     displayName: "Example",
                     version: "1.0",
                     installedAt: Date(),
                     sourceName: nil,
                     certificateID: certificateID,
                     libraryItemID: nil)
    }

    // MARK: Scheduling

    func testSchedulesBothLeadTimesForACertificateAppsDependOn() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 10 * 24 * 3600)

        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertEqual(center.added.count, 2)
        XCTAssertEqual(notifier.scheduledCount, 2)
        XCTAssertTrue(center.added.allSatisfy { $0.identifier.contains(cert.id.uuidString) })
    }

    /// A certificate nothing was signed with can lapse for free.
    func testSchedulesNothingForACertificateWithNoApps() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)

        await notifier.reschedule(certificates: [certificate(expiresIn: 10 * 24 * 3600)],
                                  apps: [app(certificateID: UUID())])

        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(notifier.scheduledCount, 0)
    }

    /// Inside the two-day window, only the twelve-hour reminder is still ahead
    /// of us - and a trigger built from a negative interval would fire at once.
    func testSkipsALeadTimeThatHasAlreadyPassed() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 24 * 3600)

        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertEqual(center.added.count, 1)
        XCTAssertTrue(center.added[0].identifier.hasSuffix(".43200"))
    }

    func testSchedulesNothingForACertificateThatHasAlreadyExpired() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: -3600)

        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertTrue(center.added.isEmpty)
    }

    // MARK: Staleness

    /// The reason scheduling rebuilds rather than reconciles: a reminder about
    /// a certificate that has since been rolled over is worse than none.
    func testRemovesItsOwnStaleRequestsAndLeavesOthersAlone() async {
        let center = FakeCenter()
        let gone = UUID()
        center.pending = ["expiry.\(gone.uuidString).172800", "someone.elses.reminder"]

        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 10 * 24 * 3600)
        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertEqual(center.removed, ["expiry.\(gone.uuidString).172800"])
        XCTAssertTrue(center.pending.contains("someone.elses.reminder"))
    }

    func testCancelAllClearsOnlyItsOwn() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 10 * 24 * 3600)
        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])
        center.pending.append("someone.elses.reminder")

        await notifier.cancelAll()

        XCTAssertEqual(center.pending, ["someone.elses.reminder"])
        XCTAssertEqual(notifier.scheduledCount, 0)
    }

    // MARK: Permission

    func testSchedulesNothingWithoutPermission() async {
        let center = FakeCenter()
        center.status = .notDetermined
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 10 * 24 * 3600)

        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(notifier.permission, .notAsked)
    }

    func testDeniedPermissionIsReportedRatherThanRetried() async {
        let center = FakeCenter()
        center.grantsAuthorization = false
        center.status = .denied
        let notifier = ExpiryNotifier(center: center)

        let granted = await notifier.requestPermission()

        XCTAssertFalse(granted)
        XCTAssertEqual(notifier.permission, .denied)
    }

    // MARK: Content

    func testContentNamesTheCertificateAndCountsTheApps() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(name: "Test iPhone", expiresIn: 10 * 24 * 3600)

        await notifier.reschedule(certificates: [cert],
                                  apps: [app(certificateID: cert.id),
                                         app(certificateID: cert.id),
                                         app(certificateID: cert.id)])

        let twoDay = center.added.first { $0.identifier.hasSuffix(".172800") }
        XCTAssertEqual(twoDay?.content.title, "3 apps stop working in 2 days")
        XCTAssertEqual(twoDay?.content.body.contains("Test iPhone"), true)
    }

    /// Verb agreement, because this string is the whole of what most users
    /// will ever read of this feature.
    func testASingleAppReadsAsOne() async {
        let center = FakeCenter()
        let notifier = ExpiryNotifier(center: center)
        let cert = certificate(expiresIn: 10 * 24 * 3600)

        await notifier.reschedule(certificates: [cert], apps: [app(certificateID: cert.id)])

        XCTAssertEqual(center.added.first?.content.title, "1 app stops working in 2 days")
    }
}
