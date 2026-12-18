//
//  SearchRankingTests.swift
//  RubidiumTests
//
//  Typed search puts the closest match first, and only uses date to break ties.
//

import XCTest
@testable import Rubidium

final class SearchRankingTests: XCTestCase {

    private func listing(_ name: String,
                         developer: String? = nil,
                         subtitle: String? = nil,
                         description: String? = nil,
                         days: Double) -> BrowseApp {
        let app = AltApp(name: name,
                         bundleIdentifier: "com.example.\(UUID().uuidString)",
                         developerName: developer,
                         subtitle: subtitle,
                         localizedDescription: description,
                         versions: [AltAppVersion(version: "1.0",
                                                  date: Date(timeIntervalSinceNow: -days * 86_400),
                                                  downloadURL: URL(string: "https://example.com/a.ipa")!,
                                                  size: 1)])
        return BrowseApp(app: app, sourceID: UUID(), sourceName: "Repo", rowID: UUID())
    }

    private func search(_ term: String, _ apps: [BrowseApp]) -> [String] {
        SourceStore.aggregate(apps, searchText: term).map(\.app.name)
    }

    func testTheClosestMatchComesBeforeANewerWeakOne() {
        let apps = [
            listing("Notes for Spotify", days: 1),
            listing("Spotify Lite", days: 2),
            listing("Music Player", description: "Works like Spotify", days: 0),
            listing("Spotify", days: 30),
            listing("Player", developer: "Spotify AB", days: 3),
            listing("Streamer", subtitle: "A spotify companion", days: 4),
        ]
        XCTAssertEqual(search("spotify", apps),
                       ["Spotify", "Spotify Lite", "Notes for Spotify", "Player", "Streamer", "Music Player"])
    }

    func testDateBreaksTiesBetweenEquallyCloseMatches() {
        let apps = [listing("Spotify Old", days: 20), listing("Spotify New", days: 1)]
        XCTAssertEqual(search("spotify", apps), ["Spotify New", "Spotify Old"])
    }

    func testWithoutASearchTermTheOrderIsStillNewestFirst() {
        let apps = [listing("Old", days: 9), listing("New", days: 1)]
        XCTAssertEqual(SourceStore.aggregate(apps).map(\.app.name), ["New", "Old"])
    }
}
