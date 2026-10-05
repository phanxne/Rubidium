//
//  ModCatalogTests.swift
//  RubidiumTests
//
//  What the Get sheet opens on and how it lays builds out. The thing most
//  worth pinning is the default: it is what an install uses when nobody
//  touches the sheet, and a beta or an incompatible build winning it would be
//  a silent wrong install.
//

import XCTest
@testable import Rubidium

final class ModCatalogTests: XCTestCase {

    private let source = UUID()

    private func build(version: String,
                       minOS: String? = nil,
                       bundle: String = "com.example.app",
                       date: TimeInterval? = nil,
                       note: String? = nil,
                       repo: String = "Repo") -> ModBuild {
        let listing = AltApp(name: "App",
                             bundleIdentifier: bundle,
                             versions: [AltAppVersion(version: version,
                                                      date: date.map { Date(timeIntervalSince1970: $0) },
                                                      localizedDescription: note,
                                                      downloadURL: URL(string: "https://example.com/\(UUID()).ipa")!,
                                                      size: 1_000,
                                                      minOSVersion: minOS)])
        return ModCatalog.builds(from: [BrowseApp(app: listing,
                                                  sourceID: source,
                                                  sourceName: repo,
                                                  rowID: UUID())])[0]
    }

    func testTheHighestVersionIsTheDefault() {
        let result = ModCatalog.defaultBuild(in: [build(version: "9.8"),
                                                  build(version: "10.2"),
                                                  build(version: "10.1")])
        XCTAssertEqual(result?.displayVersion, "10.2", "10.2 must sort above 9.8, not below it")
    }

    func testAnIncompatibleBuildDoesNotWinWhenARunnableOneExists() {
        let result = ModCatalog.defaultBuild(in: [build(version: "9.0", minOS: "99.0"),
                                                  build(version: "8.0")])
        XCTAssertEqual(result?.displayVersion, "8.0")
    }

    /// With nothing runnable there is still a build to show, so the sheet opens
    /// on something rather than nothing.
    func testWhenNothingIsCompatibleTheHighestStillOpens() {
        let result = ModCatalog.defaultBuild(in: [build(version: "9.0", minOS: "99.0"),
                                                  build(version: "8.0", minOS: "99.0")])
        XCTAssertEqual(result?.displayVersion, "9.0")
    }

    /// A beta is nearly always the highest version, so without this everyone
    /// would be handed one by default.
    func testAReleaseBuildBeatsAHigherBetaForTheDefault() {
        let beta = build(version: "5.0", bundle: "com.example.app.beta")
        let release = build(version: "4.0")
        XCTAssertEqual(ModCatalog.defaultBuild(in: [beta, release])?.displayVersion, "4.0")
    }

    func testTheDateBreaksATieBetweenBuildsOfOneVersion() {
        let older = build(version: "1.0", date: 100)
        let newer = build(version: "1.0", date: 200)
        XCTAssertEqual(ModCatalog.defaultBuild(in: [older, newer])?.date, newer.date)
    }

    func testNoBuildsMeansNoDefault() {
        XCTAssertNil(ModCatalog.defaultBuild(in: []))
    }

    func testSourcesAreListedOnceEach() {
        let names = ModCatalog.repoNames(in: [build(version: "1", repo: "Zed"),
                                              build(version: "2", repo: "alpha"),
                                              build(version: "3", repo: "Zed")])
        XCTAssertEqual(names, ["alpha", "Zed"])
    }

    /// A note is shown, never read for meaning - so the first line is simply
    /// the first line that has anything in it, whatever it says.
    func testTheFirstLineIsTheFirstNonBlankLineAsWritten() {
        XCTAssertEqual(ModCatalog.firstLine(of: "\n  \n @anyone | whatever \nsecond"), "@anyone | whatever")
        XCTAssertNil(ModCatalog.firstLine(of: "  \n "))
        XCTAssertNil(ModCatalog.firstLine(of: nil))
    }
}
