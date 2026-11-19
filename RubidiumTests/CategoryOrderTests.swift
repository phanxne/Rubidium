//
//  CategoryOrderTests.swift
//  RubidiumTests
//
//  The chip row has a fixed default order; a user's own order, once set, wins
//  over it, and anything they have not placed follows in the default.
//

import XCTest
@testable import Rubidium

@MainActor
final class CategoryOrderTests: XCTestCase {

    private func preferences() -> Preferences {
        Preferences(defaults: UserDefaults(suiteName: "category-order-\(UUID().uuidString)")!)
    }

    func testTheDefaultOrderIsTheFixedOne() {
        XCTAssertEqual(preferences().orderedCategories, CategoryStyle.defaultOrder)
    }

    func testAUserOrderGoesFirstAndTheRestFollowInTheDefault() {
        let prefs = preferences()
        prefs.categoryOrder = ["Weather", "Games"]
        let order = prefs.orderedCategories
        XCTAssertEqual(Array(order.prefix(2)), ["Weather", "Games"])
        XCTAssertEqual(order.dropFirst(2).first, "Social Networking")
        XCTAssertEqual(Set(order), Set(CategoryStyle.defaultOrder))
    }

    func testResettingGoesBackToTheDefault() {
        let prefs = preferences()
        prefs.categoryOrder = ["Weather"]
        prefs.hiddenCategories = ["Games"]
        prefs.resetCategories()
        XCTAssertEqual(prefs.orderedCategories, CategoryStyle.defaultOrder)
        XCTAssertTrue(prefs.hiddenCategories.isEmpty)
    }

    func testChipsFollowTheOrderAndSkipHiddenAndOther() {
        let prefs = preferences()
        prefs.hiddenCategories = ["Music"]
        let chips = prefs.chipCategories(["Games", "Music", "Other", "Social Networking"],
                                         name: { $0 }, count: { _ in 1 })
        XCTAssertEqual(chips, ["Social Networking", "Games"])
    }
}
