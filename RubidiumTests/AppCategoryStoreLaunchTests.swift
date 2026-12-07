//
//  AppCategoryStoreLaunchTests.swift
//  RubidiumTests
//
//  The App Store metadata cache is thousands of entries. Decoding it in the
//  store's init ran on the main thread while the app was launching, which
//  held the first frame and dropped taps for the first moments after launch.
//

import XCTest
@testable import Rubidium

@MainActor
final class AppCategoryStoreLaunchTests: XCTestCase {

    private var cacheURL: URL!

    override func setUpWithError() throws {
        cacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("metadata-\(UUID().uuidString).json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: cacheURL)
    }

    private func writeCache(count: Int) throws {
        var entries: [String: AppStoreMetadata] = [:]
        for index in 0..<count {
            entries["com.example.app\(index)"] = AppStoreMetadata(
                trackName: "App \(index)", primaryGenreName: "Utilities", genres: ["Utilities"],
                averageUserRating: 4.5, userRatingCount: index, artistName: nil, sellerName: nil,
                storeDescription: String(repeating: "Description. ", count: 40), releaseNotes: nil,
                screenshotURLs: [], artworkURL512: nil, contentAdvisoryRating: nil, advisories: [],
                version: "1.0", currentVersionReleaseDate: nil, fileSizeBytes: nil, trackViewURL: nil,
                minimumOSVersion: nil, trackId: index, artistViewURL: nil, primaryGenreId: 6002)
        }
        try JSONEncoder().encode(entries).write(to: cacheURL)
    }

    func testInitLeavesTheCacheDecodeToAnotherThread() async throws {
        try writeCache(count: 3_000)

        let store = AppCategoryStore(cacheFile: cacheURL)
        XCTAssertTrue(store.resolved.isEmpty,
                      "init decoded the whole cache before returning, on the main thread")

        await store.cacheLoaded()
        XCTAssertEqual(store.resolved.count, 3_000)
    }

    func testLoadingTheCacheAnnouncesARevision() async throws {
        try writeCache(count: 10)
        let store = AppCategoryStore(cacheFile: cacheURL)
        let before = store.revision
        await store.cacheLoaded()
        XCTAssertGreaterThan(store.revision, before,
                             "views that read metadata before the cache landed never redraw")
    }

    func testAMissingCacheStillFinishesLoading() async {
        let store = AppCategoryStore(cacheFile: cacheURL)
        await store.cacheLoaded()
        XCTAssertTrue(store.resolved.isEmpty)
    }
}
