//
//  TweakedChipTests.swift
//  RubidiumTests
//
//  The Tweaked chip is the stock apps that have a tweaked build, not a genre
//  guess. The cases worth pinning: a modified build shares its bundle
//  identifier with the app the App Store knows, so the app is found from any
//  listing and not only the one that won the dedupe, and a modded build under
//  an identifier the App Store has never heard of is left out.
//

import XCTest
@testable import Rubidium

final class TweakedChipTests: XCTestCase {

    private let source = UUID()

    private func listing(_ name: String, bundle: String, note: String? = nil) -> BrowseApp {
        let app = AltApp(name: name,
                         bundleIdentifier: bundle,
                         versions: [AltAppVersion(version: "1.0",
                                                  localizedDescription: note,
                                                  downloadURL: URL(string: "https://example.com/a.ipa")!,
                                                  size: 1_000)])
        return BrowseApp(app: app, sourceID: source, sourceName: "Repo", rowID: UUID())
    }

    private func metadata(ratings: Int) -> AppStoreMetadata {
        AppStoreMetadata(primaryGenreName: "Social Networking", genres: [],
                         userRatingCount: ratings, screenshotURLs: [], advisories: [])
    }

    func testAnAppIsTweakedWhenAnyOfItsListingsIsModified() {
        let catalogue = DiscoverFeedBuilder.catalogue(
            apps: [listing("Instagram", bundle: "com.burbn.instagram"),
                   listing("Instagram++", bundle: "com.burbn.instagram", note: "Injected with Premium")],
            featuredIDs: [])
        XCTAssertEqual(catalogue.tweakedIDs, ["com.burbn.instagram"])
    }

    func testAStockAppWithNoModifiedBuildIsNotTweaked() {
        let catalogue = DiscoverFeedBuilder.catalogue(
            apps: [listing("Calculator", bundle: "com.example.calc")], featuredIDs: [])
        XCTAssertTrue(catalogue.tweakedIDs.isEmpty)
    }

    func testTheCategoryGuessNoLongerFilesAnythingUnderTweaked() {
        XCTAssertNotEqual(AppCategorizer.guess(name: "Something tweaked cracked", subtitle: nil, description: nil),
                          "Tweaked")
    }

    func testTheChipLeadsWithTheMostRatedStockAppAndDropsUnknownIdentifiers() {
        let instagram = listing("Instagram", bundle: "com.burbn.instagram")
        let spotify = listing("Spotify", bundle: "com.spotify.client")
        let renamed = listing("Insta Mod", bundle: "com.someone.instamod")
        let inputs = DiscoverFeedInputs(
            all: [spotify, renamed, instagram],
            featured: [],
            tweakedIDs: ["com.burbn.instagram", "com.spotify.client", "com.someone.instamod"],
            resolved: ["com.burbn.instagram": metadata(ratings: 9_000_000),
                       "com.spotify.client": metadata(ratings: 4_000_000)],
            chartPositions: [:])

        let slices = DiscoverFeedBuilder.build(inputs)
        let tweaked = slices.categories.first { $0.name == "Tweaked" }
        XCTAssertEqual(tweaked?.apps.map(\.app.name), ["Instagram", "Spotify"])
    }
}
