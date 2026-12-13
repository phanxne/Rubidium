//
//  LibraryEntryTests.swift
//  RubidiumTests
//
//  Library shows one row per app: an original and what was signed from it.
//

import XCTest
@testable import Rubidium

// DeveloperToolsSupport, which XCTest pulls in, has a LibraryItem of its own.
private typealias LibraryItem = Rubidium.LibraryItem

final class LibraryEntryTests: XCTestCase {

    // MARK: Fixtures

    private func item(_ kind: LibraryItemKind,
                      id: UUID = UUID(),
                      name: String = "Example",
                      originalID: UUID? = nil,
                      certificateID: UUID? = nil,
                      age: TimeInterval = 0) -> LibraryItem {
        LibraryItem(id: id,
                    displayName: name,
                    bundleIdentifier: "com.example.app",
                    version: "1.0",
                    kind: kind,
                    fileName: "\(id.uuidString).ipa",
                    fileSize: 1024,
                    createdAt: Date(timeIntervalSince1970: 1_000_000 - age),
                    sourceName: nil,
                    sourceAppName: nil,
                    originalItemID: originalID,
                    certificateID: certificateID)
    }

    private func certificate(id: UUID, expired: Bool = false) -> StoredCertificate {
        StoredCertificate(id: id, name: "Cert", teamIdentifier: nil, appIdentifier: nil,
                          expirationDate: Date().addingTimeInterval(expired ? -86_400 : 86_400 * 200),
                          createdAt: Date(), keychainAccount: "account",
                          format: .pkcs12, profileFilename: "p.mobileprovision",
                          provisionedDeviceCount: 1, entitlementKeys: [], isDefault: true)
    }

    // MARK: Grouping

    func testSignedAppTakesOneRow() {
        let original = item(.unsigned, age: 100)
        let signed = item(.signed, originalID: original.id)

        let entries = LibraryStore.entries(unsigned: [original], signed: [signed])

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].id, original.id)
        XCTAssertEqual(entries[0].original, original)
        XCTAssertEqual(entries[0].signedCopies, [signed])
        XCTAssertEqual(entries[0].shown, signed, "The row shows what gets installed")
    }

    func testEveryItemBelongsToExactlyOneEntry() {
        let a = item(.unsigned, name: "A", age: 50)
        let aOld = item(.signed, originalID: a.id, age: 40)
        let aNew = item(.signed, originalID: a.id, age: 10)
        let b = item(.unsigned, name: "B", age: 30)
        let orphanOriginal = UUID()
        let orphan1 = item(.signed, originalID: orphanOriginal, age: 20)
        let orphan2 = item(.signed, originalID: orphanOriginal, age: 5)
        let loose = item(.signed, age: 1)

        let entries = LibraryStore.entries(unsigned: [a, b],
                                           signed: [aOld, aNew, orphan1, orphan2, loose])

        XCTAssertEqual(entries.count, 4)
        let all = entries.flatMap(\.items).map(\.id)
        XCTAssertEqual(all.count, 7)
        XCTAssertEqual(Set(all).count, 7)

        let entryA = entries.first { $0.id == a.id }
        XCTAssertEqual(entryA?.signedCopies, [aNew, aOld], "Newest signed copy first")

        let orphans = entries.first { $0.id == orphanOriginal }
        XCTAssertNil(orphans?.original)
        XCTAssertEqual(orphans?.signedCopies, [orphan2, orphan1])

        XCTAssertNotNil(entries.first { $0.id == loose.id })
    }

    func testSameBundleIdentifierFromDifferentOriginalsStaysTwoRows() {
        let first = item(.unsigned, name: "Mod A")
        let second = item(.unsigned, name: "Mod B")

        let entries = LibraryStore.entries(unsigned: [first, second], signed: [])

        XCTAssertEqual(entries.count, 2)
    }

    func testNewestActivityFirst() {
        let older = item(.unsigned, name: "Older", age: 100)
        let newer = item(.unsigned, name: "Newer", age: 50)
        // Signing the older one just now moves it to the top.
        let signed = item(.signed, originalID: older.id, age: 0)

        let entries = LibraryStore.entries(unsigned: [older, newer], signed: [signed])

        XCTAssertEqual(entries.map(\.id), [older.id, newer.id])
    }

    // MARK: Status

    func testUnsignedAppOffersSign() {
        let original = item(.unsigned)
        let entry = LibraryEntry(original: original, signedCopies: [])

        let status = LibraryEntryStatus(entry: entry, certificates: [], signsOnInstall: false,
                                        fileExists: { _ in true })

        XCTAssertEqual(status.state, .notSigned)
        XCTAssertEqual(status.action, .sign(original))
        XCTAssertEqual(status.actionLabel, "Sign")
    }

    func testSignedAppOffersInstall() {
        let certID = UUID()
        let original = item(.unsigned)
        let signed = item(.signed, originalID: original.id, certificateID: certID)
        let entry = LibraryEntry(original: original, signedCopies: [signed])

        let status = LibraryEntryStatus(entry: entry, certificates: [certificate(id: certID)],
                                        signsOnInstall: false, fileExists: { _ in true })

        XCTAssertEqual(status.state, .signed)
        XCTAssertEqual(status.action, .install(signed))
        XCTAssertEqual(status.actionLabel, "Install")
    }

    func testExpiredCertificateOffersSigningAgain() {
        let certID = UUID()
        let original = item(.unsigned)
        let signed = item(.signed, originalID: original.id, certificateID: certID)
        let entry = LibraryEntry(original: original, signedCopies: [signed])

        let status = LibraryEntryStatus(entry: entry,
                                        certificates: [certificate(id: certID, expired: true)],
                                        signsOnInstall: false, fileExists: { _ in true })

        XCTAssertEqual(status.state, .certificateExpired)
        XCTAssertEqual(status.action, .sign(original))
    }

    func testRemovedCertificateOffersSigningAgain() {
        let original = item(.unsigned)
        let signed = item(.signed, originalID: original.id, certificateID: UUID())
        let entry = LibraryEntry(original: original, signedCopies: [signed])

        let status = LibraryEntryStatus(entry: entry, certificates: [], signsOnInstall: false,
                                        fileExists: { _ in true })

        XCTAssertEqual(status.state, .certificateRemoved)
        XCTAssertEqual(status.action, .sign(original))
    }

    func testMissingSignedFileFallsBackToTheOriginal() {
        let original = item(.unsigned)
        let signed = item(.signed, originalID: original.id)
        let entry = LibraryEntry(original: original, signedCopies: [signed])

        let status = LibraryEntryStatus(entry: entry, certificates: [], signsOnInstall: false,
                                        fileExists: { $0.id == original.id })

        XCTAssertEqual(status.state, .notSigned)
        XCTAssertEqual(status.action, .sign(original))
    }

    func testNothingOnDiskHasNoAction() {
        let entry = LibraryEntry(original: item(.unsigned), signedCopies: [])

        let status = LibraryEntryStatus(entry: entry, certificates: [], signsOnInstall: false,
                                        fileExists: { _ in false })

        XCTAssertEqual(status.state, .fileMissing)
        XCTAssertEqual(status.action, .none)
        XCTAssertNil(status.actionLabel)
    }

    func testUnifiedInstallCallsSigningInstall() {
        let original = item(.unsigned)
        let entry = LibraryEntry(original: original, signedCopies: [])

        let status = LibraryEntryStatus(entry: entry, certificates: [], signsOnInstall: true,
                                        fileExists: { _ in true })

        XCTAssertEqual(status.action, .sign(original))
        XCTAssertEqual(status.actionLabel, "Install")
    }

    func testDeleteMessageNamesWhatGoes() {
        let original = item(.unsigned)
        let one = LibraryEntry(original: original,
                               signedCopies: [item(.signed, originalID: original.id)])
        XCTAssertTrue(LibraryTab.deleteMessage(for: one).contains("the imported IPA and its signed copy"))

        let two = LibraryEntry(original: original,
                               signedCopies: [item(.signed, originalID: original.id),
                                              item(.signed, originalID: original.id)])
        XCTAssertTrue(LibraryTab.deleteMessage(for: two).contains("its 2 signed copies"))
    }
}
