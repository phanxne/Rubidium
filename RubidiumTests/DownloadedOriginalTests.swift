//
//  DownloadedOriginalTests.swift
//  RubidiumTests
//
//  Which Library item a listing's Get button treats as already downloaded.
//  Matching on the bundle identifier alone would put Sign on one mod's page
//  over another mod's file, so the listing has to match exactly.
//

import XCTest
@testable import Rubidium

private typealias LibraryItem = Rubidium.LibraryItem

final class DownloadedOriginalTests: XCTestCase {

    private func original(listing: String? = "Ladder",
                          source: String? = "Repo",
                          bundleID: String = "com.ladder.bootcamp",
                          version: String? = "4.6.1",
                          kind: LibraryItemKind = .unsigned,
                          createdAt: Date = Date()) -> LibraryItem {
        let id = UUID()
        return LibraryItem(id: id,
                           displayName: "Ladder",
                           bundleIdentifier: bundleID,
                           version: version,
                           kind: kind,
                           fileName: "\(id.uuidString).ipa",
                           fileSize: 1024,
                           createdAt: createdAt,
                           sourceName: source,
                           sourceAppName: listing,
                           originalItemID: nil,
                           certificateID: nil)
    }

    private func match(_ items: [LibraryItem], version: String? = "4.6.1") -> LibraryItem? {
        LibraryStore.downloadedOriginal(in: items,
                                        forListing: "Ladder",
                                        sourceName: "Repo",
                                        bundleIdentifier: "com.ladder.bootcamp",
                                        version: version)
    }

    func testFindsTheListingsOwnDownload() {
        let item = original()
        XCTAssertEqual(match([item])?.id, item.id)
    }

    func testIgnoresOtherListingsSharingTheBundleIdentifier() {
        XCTAssertNil(match([original(listing: "Ladder Mod")]))
        XCTAssertNil(match([original(source: "Other Repo")]))
        XCTAssertNil(match([original(listing: nil)]))
    }

    func testIgnoresSignedCopies() {
        XCTAssertNil(match([original(kind: .signed)]))
    }

    func testPrefersTheExactVersion() {
        let old = original(version: "4.6.0", createdAt: Date())
        let exact = original(version: "4.6.1", createdAt: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(match([old, exact])?.id, exact.id)
    }

    /// A repository's declared version and the IPA's own often disagree, so a
    /// listing's download still counts when no version matches: the newest one.
    func testFallsBackToTheNewestDownloadOfTheListing() {
        let older = original(version: "4.6", createdAt: Date(timeIntervalSinceNow: -60))
        let newer = original(version: "4.6 (build 2)", createdAt: Date())
        XCTAssertEqual(match([older, newer])?.id, newer.id)
    }
}
