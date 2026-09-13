//
//  AppIDBudgetTests.swift
//  RubidiumTests
//
//  The one question worth asking before a batch of signatures: is there any
//  allowance left for new identifiers.
//
//  Cheap to get subtly wrong and expensive to get wrong in practice - a budget
//  that counts re-signs as new registrations tells somebody they are out of
//  allowance on the one day they most need to use it.
//
//  There used to be a second question here, about whether a profile's App ID
//  "covers" a bundle identifier. It was answered wrongly and its tests passed
//  anyway, because they only ever checked the rule against itself. Both are
//  gone; see the note on `AppIDBudget`.
//

import XCTest
@testable import Rubidium

private typealias LibraryItem = Rubidium.LibraryItem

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
