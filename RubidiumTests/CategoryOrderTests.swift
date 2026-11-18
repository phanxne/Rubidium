//
//  CategoryOrderTests.swift
//  RubidiumTests
//
//  The chip row's default order is the busiest category first; a user's own
//  order, once set, wins over it.
//

import XCTest
@testable import Rubidium

@MainActor
final class CategoryOrderTests: XCTestCase {

    private func preferences() -> Preferences {
        Preferences(defaults: UserDefaults(suiteName: "category-order-\(UUID().uuidString)")!)
    }

    func testTheBusiestCategoryComesFirstByDefault() {
        let prefs = preferences()
        prefs.updateCategoryCounts(["Games": 40, "Music": 900, "Finance": 12])
        XCTAssertEqual(Array(prefs.orderedCategories.prefix(3)), ["Music", "Games", "Finance"])
    }

    func testCategoriesWithNoCountFollowInTheAppStoreOrder() {
        let prefs = preferences()
        prefs.updateCategoryCounts(["Finance": 5])
        let order = prefs.orderedCategories
        XCTAssertEqual(order.first, "Finance")
        XCTAssertLessThan(order.firstIndex(of: "Games")!, order.firstIndex(of: "Music")!)
    }

    func testAUserOrderOutranksTheCounts() {
        let prefs = preferences()
        prefs.updateCategoryCounts(["Games": 40, "Music": 900])
        prefs.categoryOrder = ["Games"]
        XCTAssertEqual(prefs.orderedCategories.first, "Games")
        XCTAssertEqual(prefs.orderedCategories.dropFirst().first, "Music")
    }

    func testResettingGoesBackToBusiestFirst() {
        let prefs = preferences()
        prefs.updateCategoryCounts(["Games": 40, "Music": 900])
        prefs.categoryOrder = ["Games"]
        prefs.resetCategories()
        XCTAssertEqual(prefs.orderedCategories.first, "Music")
    }

    func testOtherIsNeverAChip() {
        let prefs = preferences()
        prefs.updateCategoryCounts(["Other": 5_000, "Music": 1])
        XCTAssertFalse(prefs.orderedCategories.contains("Other"))
    }
}
