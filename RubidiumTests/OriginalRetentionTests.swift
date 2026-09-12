//
//  OriginalRetentionTests.swift
//  RubidiumTests
//
//  Which downloaded originals can be deleted without costing a future
//  re-sign. Getting this wrong is expensive in one direction and silent in
//  the other: delete too eagerly and an expiry means re-downloading apps the
//  repository may no longer carry; keep everything and the Library grows
//  without bound.
//

import XCTest
@testable import Rubidium

/// `DeveloperToolsSupport`, which XCTest pulls in, exports a `LibraryItem` of
/// its own. Inside the app target Rubidium's shadows it; from out here both are
/// imported types and the name is ambiguous, so say which one is meant.
private typealias LibraryItem = Rubidium.LibraryItem

@MainActor
final class OriginalRetentionTests: XCTestCase {

    // MARK: Fixtures

    private func original(id: UUID = UUID(), createdAt: Date = Date()) -> LibraryItem {
        LibraryItem(id: id,
                    displayName: "Example",
                    bundleIdentifier: "com.example.app",
                    version: "1.0",
                    kind: .unsigned,
                    fileName: "\(id.uuidString).ipa",
                    fileSize: 1024,
                    createdAt: createdAt,
                    sourceName: "Repo",
                    sourceAppName: "Example",
                    originalItemID: nil,
                    certificateID: nil)
    }

    private func signed(of originalID: UUID) -> LibraryItem {
        LibraryItem(id: UUID(),
                    displayName: "Example",
                    bundleIdentifier: "com.example.app",
                    version: "1.0",
                    kind: .signed,
                    fileName: "signed.ipa",
                    fileSize: 1024,
                    createdAt: Date(),
                    sourceName: "Repo",
                    sourceAppName: nil,
                    originalItemID: originalID,
                    certificateID: UUID())
    }

    private func installed(libraryItemID: UUID?) -> InstalledApp {
        InstalledApp(id: UUID(),
                     bundleIdentifier: "com.example.app",
                     displayName: "Example",
                     version: "1.0",
                     installedAt: Date(),
                     sourceName: "Repo",
                     certificateID: UUID(),
                     libraryItemID: libraryItemID)
    }

    // MARK: Cases

    /// The whole point of keeping originals: this is the file a rollover
    /// re-signs from when the certificate lapses.
    func testAnOriginalAnInstalledAppPointsAtIsKept() {
        let item = original()

        let spare = LibraryStore.originalsNotNeeded(unsigned: [item],
                                                    signed: [signed(of: item.id)],
                                                    installed: [installed(libraryItemID: item.id)])

        XCTAssertTrue(spare.isEmpty)
    }

    func testAnOriginalWithASignedCopyAndNoInstallIsSpare() {
        let item = original()

        let spare = LibraryStore.originalsNotNeeded(unsigned: [item],
                                                    signed: [signed(of: item.id)],
                                                    installed: [])

        XCTAssertEqual(spare.map(\.id), [item.id])
    }

    /// Deleting this one would delete the app, not deduplicate it - there is
    /// nothing signed to fall back on.
    func testAnOriginalWithNoSignedCopyIsNeverSpare() {
        let item = original()

        let spare = LibraryStore.originalsNotNeeded(unsigned: [item], signed: [], installed: [])

        XCTAssertTrue(spare.isEmpty)
    }

    /// An install pointing somewhere else does not protect this original.
    func testAnUnrelatedInstallDoesNotKeepAnOriginalAlive() {
        let item = original()

        let spare = LibraryStore.originalsNotNeeded(
            unsigned: [item],
            signed: [signed(of: item.id)],
            installed: [installed(libraryItemID: UUID())])

        XCTAssertEqual(spare.map(\.id), [item.id])
    }

    /// A record written before Rubidium tracked the original - it cannot
    /// vouch for any particular file, so it protects none of them.
    func testAnInstallWithNoRecordedOriginalProtectsNothing() {
        let item = original()

        let spare = LibraryStore.originalsNotNeeded(unsigned: [item],
                                                    signed: [signed(of: item.id)],
                                                    installed: [installed(libraryItemID: nil)])

        XCTAssertEqual(spare.map(\.id), [item.id])
    }

    func testSpareOriginalsComeBackNewestFirst() {
        let older = original(createdAt: Date(timeIntervalSince1970: 1_000))
        let newer = original(createdAt: Date(timeIntervalSince1970: 2_000))

        let spare = LibraryStore.originalsNotNeeded(
            unsigned: [older, newer],
            signed: [signed(of: older.id), signed(of: newer.id)],
            installed: [])

        XCTAssertEqual(spare.map(\.id), [newer.id, older.id])
    }
}
