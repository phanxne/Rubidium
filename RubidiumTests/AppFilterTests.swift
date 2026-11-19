//
//  AppFilterTests.swift
//  RubidiumTests
//
//  The rules, the match mode, the sort, and the store that keeps presets.
//

import XCTest
@testable import Rubidium

final class AppFilterTests: XCTestCase {

    private let source = UUID()

    private func app(_ name: String,
                     bundle: String? = nil,
                     description: String? = nil,
                     notes: String? = nil,
                     megabytes: Int64 = 10,
                     days: Double = 5,
                     repo: String = "Repo") -> BrowseApp {
        let listing = AltApp(name: name,
                             bundleIdentifier: bundle ?? "com.example.\(name.lowercased())",
                             localizedDescription: description,
                             versions: [AltAppVersion(version: "1.0",
                                                      date: Date(timeIntervalSinceNow: -days * 86_400),
                                                      localizedDescription: notes,
                                                      downloadURL: URL(string: "https://example.com/a.ipa")!,
                                                      size: megabytes * 1_000_000)])
        return BrowseApp(app: listing, sourceID: source, sourceName: repo, rowID: UUID())
    }

    private func names(_ filter: AppFilter, _ apps: [BrowseApp]) -> [String] {
        filter.apply(to: apps, context: .bare).map(\.app.name)
    }

    func testDescriptionContainsIgnoresCaseAndAccents() {
        let filter = AppFilter(rules: [FilterRule(field: .description, op: .contains, value: "cafe")])
        XCTAssertEqual(names(filter, [app("A", description: "A CAFÉ finder"), app("B", description: "Maps")]), ["A"])
    }

    func testDoesNotContainKeepsAppsWithNoDescription() {
        let filter = AppFilter(rules: [FilterRule(field: .description, op: .notContains, value: "ads")])
        XCTAssertEqual(names(filter, [app("A", description: "Has ads"), app("B")]), ["B"])
    }

    func testStartsEndsAndEquals() {
        let apps = [app("Instagram"), app("Instagram++"), app("Spotify")]
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .name, op: .startsWith, value: "insta")]), apps),
                       ["Instagram", "Instagram++"])
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .name, op: .endsWith, value: "++")]), apps),
                       ["Instagram++"])
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .name, op: .equals, value: "spotify")]), apps),
                       ["Spotify"])
    }

    func testAPatternMatchesAndABadOneMatchesNothing() {
        let apps = [app("YouTube 19.2"), app("Maps")]
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .name, op: .matches, value: "\\d+\\.\\d+")]), apps),
                       ["YouTube 19.2"])
        let bad = FilterRule(field: .name, op: .matches, value: "([")
        XCTAssertTrue(bad.isInvalid)
        XCTAssertTrue(names(AppFilter(rules: [bad]), apps).isEmpty)
    }

    func testAnIncompleteRuleIsIgnoredNotEmptying() {
        let filter = AppFilter(rules: [FilterRule(field: .description, op: .contains, value: "  ")])
        XCTAssertEqual(names(filter, [app("A"), app("B")]).count, 2)
    }

    func testAllVersusAny() {
        let apps = [app("A", description: "one two"), app("B", description: "one"), app("C", description: "two")]
        let rules = [FilterRule(field: .description, op: .contains, value: "one"),
                     FilterRule(field: .description, op: .contains, value: "two")]
        XCTAssertEqual(names(AppFilter(rules: rules, match: .all), apps), ["A"])
        XCTAssertEqual(Set(names(AppFilter(rules: rules, match: .any), apps)), ["A", "B", "C"])
    }

    func testSizeAndAgeRules() {
        let apps = [app("Small", megabytes: 20, days: 3), app("Big", megabytes: 300, days: 90)]
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .size, op: .lessThan, value: "50")]), apps), ["Small"])
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .updated, op: .withinDays, value: "30")]), apps), ["Small"])
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .updated, op: .olderThanDays, value: "30")]), apps), ["Big"])
    }

    func testUnlockTierAndNone() {
        let apps = [app("Mod", notes: "Injected with Premium"), app("Stock")]
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .unlock, op: .notEquals, value: "None")]), apps), ["Mod"])
        XCTAssertEqual(names(AppFilter(rules: [FilterRule(field: .unlock, op: .equals, value: "None")]), apps), ["Stock"])
    }

    func testSortPutsAppsWithNothingToSortOnLast() {
        let apps = [app("A", megabytes: 5), app("B", megabytes: 50), app("C", megabytes: 20)]
        XCTAssertEqual(names(AppFilter(sortKey: .size, ascending: true), apps), ["A", "C", "B"])
        XCTAssertEqual(names(AppFilter(sortKey: .size, ascending: false), apps), ["B", "C", "A"])
        let rated = AppFilter(sortKey: .rating)
        XCTAssertEqual(rated.apply(to: apps, context: .bare).count, 3)
    }

    @MainActor
    func testTheStoreSeedsOnceAndKeepsDeletions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        let defaults = UserDefaults(suiteName: "filters-\(UUID().uuidString)")!
        let first = FilterStore(url: url, defaults: defaults)
        XCTAssertEqual(first.presets.count, FilterStore.starterSet.count)

        first.delete(at: IndexSet(integersIn: 0..<first.presets.count))
        let second = FilterStore(url: url, defaults: defaults)
        XCTAssertTrue(second.presets.isEmpty, "deleting the starter set must stick")

        second.restoreStarterSet()
        XCTAssertEqual(second.presets.count, FilterStore.starterSet.count)

        var edited = second.presets[0]
        edited.name = "Mine"
        second.update(edited)
        second.duplicate(edited)
        XCTAssertEqual(second.presets.last?.name, "Mine Copy")
        XCTAssertNotEqual(second.presets.last?.id, edited.id)
        XCTAssertEqual(FilterStore(url: url, defaults: defaults).presets.first?.name, "Mine")
    }
}
