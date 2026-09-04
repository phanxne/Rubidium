//
//  TweakCatalogTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class TweakCatalogTests: XCTestCase {

    // MARK: Fixtures

    private func tweak(_ id: String,
                       order: Int = 100,
                       min: String? = nil,
                       max: String? = nil,
                       requires: [String]? = nil) -> TweakDefinition {
        TweakDefinition(id: id,
                        name: id.capitalized,
                        summary: nil,
                        repo: "owner/\(id)",
                        assetPattern: "^\(id).*\\.dylib$",
                        minAppVersion: min,
                        maxAppVersion: max,
                        injectOrder: order,
                        requires: requires,
                        isExperimental: nil)
    }

    private func catalog(_ tweaks: [TweakDefinition],
                         bundleID: String = "com.google.ios.youtube") -> TweakCatalog {
        TweakCatalog(schemaVersion: 1,
                     updatedAt: nil,
                     entries: [TweakCatalogEntry(bundleIdentifier: bundleID,
                                                 appName: "YouTube",
                                                 tweaks: tweaks)])
    }

    // MARK: Version fit

    func testUnboundedTweakFitsAnyVersion() {
        let t = tweak("uyou")
        XCTAssertTrue(t.fitsAppVersion("19.10.1"))
        XCTAssertTrue(t.fitsAppVersion(nil))
    }

    func testVersionSpecificTweakRejectsWhenNoVersionKnown() {
        // A tweak with bounds must not claim to fit an app whose version we
        // can't read - that would inject a mismatched build.
        let t = tweak("uyou", min: "19.0.0")
        XCTAssertFalse(t.fitsAppVersion(nil))
    }

    func testMinBoundIsInclusive() {
        let t = tweak("uyou", min: "19.0.0")
        XCTAssertTrue(t.fitsAppVersion("19.0.0"))
        XCTAssertFalse(t.fitsAppVersion("18.49.0"))
    }

    func testMaxBoundIsInclusive() {
        let t = tweak("uyou", max: "19.10.0")
        XCTAssertTrue(t.fitsAppVersion("19.10.0"))
        XCTAssertFalse(t.fitsAppVersion("19.11.0"))
    }

    func testNumericComparisonNotLexical() {
        // "19.9" must be treated as less than "19.10", which a plain string
        // compare gets wrong.
        let t = tweak("uyou", min: "19.9.0", max: "19.20.0")
        XCTAssertTrue(t.fitsAppVersion("19.10.0"))
    }

    // MARK: Matching

    func testNoEntryReturnsEmpty() {
        let c = catalog([tweak("uyou")])
        XCTAssertTrue(c.compatibleTweaks(forBundleIdentifier: "com.unknown.app",
                                         appVersion: "1.0").isEmpty)
    }

    func testFiltersOutUnfitTweaks() {
        let c = catalog([tweak("uyou", min: "19.0.0"),
                         tweak("ryd", max: "18.0.0")])
        let result = c.compatibleTweaks(forBundleIdentifier: "com.google.ios.youtube",
                                        appVersion: "19.5.0")
        XCTAssertEqual(result.map(\.id), ["uyou"])
    }

    func testSortsByInjectOrder() {
        let c = catalog([tweak("second", order: 200),
                         tweak("first", order: 10)])
        let result = c.compatibleTweaks(forBundleIdentifier: "com.google.ios.youtube",
                                        appVersion: "19.5.0")
        XCTAssertEqual(result.map(\.id), ["first", "second"])
    }

    func testPullsInRequiredDependencyEvenIfVersionUnfit() {
        // ellekit is version-bounded out on its own, but uyou needs it, so it
        // must still be injected - ahead of uyou by inject order.
        let c = catalog([tweak("uyou", order: 100, requires: ["ellekit"]),
                         tweak("ellekit", order: 1, max: "0.0.1")])
        let result = c.compatibleTweaks(forBundleIdentifier: "com.google.ios.youtube",
                                        appVersion: "19.5.0")
        XCTAssertEqual(result.map(\.id), ["ellekit", "uyou"])
    }

    func testDeduplicatesSharedDependency() {
        let c = catalog([tweak("a", order: 50, requires: ["shim"]),
                         tweak("b", order: 60, requires: ["shim"]),
                         tweak("shim", order: 1)])
        let result = c.compatibleTweaks(forBundleIdentifier: "com.google.ios.youtube",
                                        appVersion: "19.5.0")
        XCTAssertEqual(result.map(\.id), ["shim", "a", "b"])
    }

    // MARK: Decoding

    func testDecodesWireFormat() throws {
        let json = """
        {
          "schemaVersion": 1,
          "updatedAt": "2026-08-31T00:00:00Z",
          "entries": [
            {
              "bundleIdentifier": "com.google.ios.youtube",
              "appName": "YouTube",
              "tweaks": [
                {
                  "id": "uyou",
                  "name": "uYouPlus",
                  "repo": "arichac/uYouPlus",
                  "assetPattern": "^uYouPlus.*\\\\.dylib$",
                  "minAppVersion": "19.0.0",
                  "injectOrder": 100
                }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let catalog = try decoder.decode(TweakCatalog.self, from: json)

        XCTAssertEqual(catalog.schemaVersion, 1)
        XCTAssertNotNil(catalog.updatedAt)
        let entry = try XCTUnwrap(catalog.entry(forBundleIdentifier: "com.google.ios.youtube"))
        XCTAssertEqual(entry.tweaks.first?.id, "uyou")
        XCTAssertEqual(entry.tweaks.first?.minAppVersion, "19.0.0")
        XCTAssertNil(entry.tweaks.first?.requires)
    }
}
