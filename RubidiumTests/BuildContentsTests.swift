//
//  BuildContentsTests.swift
//  RubidiumTests
//
//  Reading what is inside a build, and grouping builds by it.
//
//  The zips here are assembled in memory so each test controls exactly the
//  structure it is about: a directory too big for the tail read, a ZIP64
//  record, an archive comment that contains the end-of-directory signature.
//

import XCTest
@testable import Rubidium

// MARK: - A zip assembled by hand

private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
private func le32(_ value: UInt32) -> Data {
    Data((0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) })
}
private func le64(_ value: UInt64) -> Data {
    Data((0..<8).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) })
}

private struct ZipBuilder {

    struct Member {
        var name: String
        var crc: UInt32 = 0
        var size: UInt32 = 0
        /// When set, the real size lives in a ZIP64 extra field.
        var zip64Size: UInt64?
    }

    var members: [Member] = []
    var comment = Data()
    var zip64Directory = false

    func build() -> Data {
        var out = Data()
        var offsets: [UInt32] = []

        // Local headers. Their contents are never read - only the central
        // directory is - but they put the directory at a realistic offset.
        for member in members {
            offsets.append(UInt32(out.count))
            out += le32(0x0403_4b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            out += le32(member.crc) + le32(0) + le32(0)
            out += le16(UInt16(member.name.utf8.count)) + le16(0)
            out += Data(member.name.utf8)
        }

        let directoryStart = UInt64(out.count)
        var directory = Data()
        for (index, member) in members.enumerated() {
            var extra = Data()
            if let big = member.zip64Size {
                extra = le16(0x0001) + le16(8) + le64(big)
            }
            directory += le32(0x0201_4b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            directory += le32(member.crc) + le32(0)
            directory += le32(member.zip64Size != nil ? 0xFFFF_FFFF : member.size)
            directory += le16(UInt16(member.name.utf8.count)) + le16(UInt16(extra.count)) + le16(0)
            directory += le16(0) + le16(0) + le32(0)
            directory += le32(offsets[index])
            directory += Data(member.name.utf8) + extra
        }
        out += directory

        if zip64Directory {
            let recordStart = UInt64(out.count)
            out += le32(0x0606_4b50) + le64(44) + le16(45) + le16(45) + le32(0) + le32(0)
            out += le64(UInt64(members.count)) + le64(UInt64(members.count))
            out += le64(UInt64(directory.count)) + le64(directoryStart)
            out += le32(0x0706_4b50) + le32(0) + le64(recordStart) + le32(1)
        }

        out += le32(0x0605_4b50) + le16(0) + le16(0)
        out += zip64Directory ? le16(0xFFFF) + le16(0xFFFF) : le16(UInt16(members.count)) + le16(UInt16(members.count))
        out += zip64Directory ? le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF)
                              : le32(UInt32(directory.count)) + le32(UInt32(directoryStart))
        out += le16(UInt16(comment.count)) + comment
        return out
    }
}

/// Counts how many ranged reads a parse needed.
private final class ReadLog {
    var reads: [(offset: Int64, length: Int64)] = []
}

private func entries(of zip: Data, log: ReadLog = ReadLog()) async throws -> [ZipEntry] {
    let total = Int64(zip.count)
    let tail = zip.suffix(ZipDirectory.tailLength)
    return try await ZipDirectory.entries(totalLength: total, tail: Data(tail)) { offset, length in
        log.reads.append((offset, length))
        return Data(zip[Int(offset)..<Int(offset + length)])
    }
}

// MARK: - Reading the directory

final class ZipDirectoryTests: XCTestCase {

    func testReadsNamesCRCsAndSizes() async throws {
        var zip = ZipBuilder()
        zip.members = [
            .init(name: "Payload/Foo.app/Info.plist", crc: 0xDEAD_BEEF, size: 1234),
            .init(name: "Payload/Foo.app/Foo", crc: 7, size: 99),
        ]
        let found = try await entries(of: zip.build())

        XCTAssertEqual(found.map(\.name), ["Payload/Foo.app/Info.plist", "Payload/Foo.app/Foo"])
        XCTAssertEqual(found[0].crc32, 0xDEAD_BEEF)
        XCTAssertEqual(found[0].uncompressedSize, 1234)
    }

    /// The common case for a small archive: the directory is inside the tail
    /// that was already fetched, so a second request would be a waste.
    func testADirectoryInsideTheTailNeedsNoSecondRead() async throws {
        var zip = ZipBuilder()
        zip.members = [.init(name: "a"), .init(name: "b")]
        let log = ReadLog()

        _ = try await entries(of: zip.build(), log: log)
        XCTAssertTrue(log.reads.isEmpty)
    }

    /// A localised app has thousands of entries, so its directory is far
    /// bigger than the tail. It must be fetched in one further read, of
    /// exactly its own extent.
    func testAnOversizedDirectoryIsFetchedInOneRead() async throws {
        var zip = ZipBuilder()
        zip.members = (0..<3_000).map { .init(name: "Payload/Foo.app/lang\($0).lproj/Localizable.strings") }
        let data = zip.build()
        let log = ReadLog()

        let found = try await entries(of: data, log: log)

        XCTAssertEqual(found.count, 3_000)
        XCTAssertEqual(log.reads.count, 1)
        XCTAssertGreaterThan(log.reads[0].length, Int64(ZipDirectory.tailLength))
    }

    func testZip64DirectoryAndMemberSize() async throws {
        var zip = ZipBuilder()
        zip.zip64Directory = true
        zip.members = [
            .init(name: "small", crc: 1, size: 10),
            .init(name: "huge", crc: 2, size: 0, zip64Size: 5_000_000_000),
        ]
        let found = try await entries(of: zip.build())

        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].uncompressedSize, 10)
        XCTAssertEqual(found[1].uncompressedSize, 5_000_000_000)
    }

    /// A comment that happens to contain the end-of-directory signature must
    /// not be mistaken for the record - the real one is the candidate whose own
    /// comment length reaches exactly to the end of the file.
    func testACommentContainingTheSignatureIsNotTakenForTheRecord() async throws {
        var zip = ZipBuilder()
        zip.members = [.init(name: "only")]
        zip.comment = Data("note ".utf8) + le32(0x0605_4b50) + Data("trailing".utf8)

        let found = try await entries(of: zip.build())
        XCTAssertEqual(found.map(\.name), ["only"])
    }

    func testRandomBytesAreNotAZip() async {
        let junk = Data((0..<500).map { UInt8($0 % 251) })
        do {
            _ = try await entries(of: junk)
            XCTFail("junk parsed as a zip")
        } catch {
            XCTAssertEqual(error as? ZipDirectoryError, .notAZip)
        }
    }

    /// The directory size is read from the file, and the file is untrusted: a
    /// field claiming 100 MB must not become a 100 MB request.
    func testAHostileDirectorySizeIsRefused() async {
        var data = Data()
        data += le32(0x0605_4b50) + le16(0) + le16(0) + le16(1) + le16(1)
        data += le32(100 * 1_048_576) + le32(0) + le16(0)

        do {
            _ = try await ZipDirectory.entries(totalLength: Int64(data.count), tail: data) { _, _ in
                XCTFail("must not read")
                return Data()
            }
            XCTFail("accepted a 100 MB directory")
        } catch {
            XCTAssertEqual(error as? ZipDirectoryError, .tooLarge)
        }
    }

    func testTotalLengthFromContentRange() {
        XCTAssertEqual(RemoteZipReader.totalLength(from: "bytes 100-199/12345"), 12345)
        XCTAssertNil(RemoteZipReader.totalLength(from: "bytes */*"))
        XCTAssertNil(RemoteZipReader.totalLength(from: nil))
    }
}

// MARK: - Fingerprinting

final class BuildFingerprintTests: XCTestCase {

    private func entry(_ name: String, crc: UInt32 = 0, size: UInt64 = 0) -> ZipEntry {
        ZipEntry(name: name, crc32: crc, uncompressedSize: size)
    }

    func testItemsAreTheTopLevelThingsInsideTheApp() {
        XCTAssertEqual(BuildFingerprint.item(for: "Payload/Foo.app/Frameworks/Bar.framework/Bar"),
                       "Frameworks/Bar.framework")
        XCTAssertEqual(BuildFingerprint.item(for: "Payload/Foo.app/Frameworks/Tweak.dylib"),
                       "Frameworks/Tweak.dylib")
        XCTAssertEqual(BuildFingerprint.item(for: "Payload/Foo.app/tweak.dylib"), "tweak.dylib")
        XCTAssertEqual(BuildFingerprint.item(for: "Payload/Foo.app/PlugIns/Share.appex/Info.plist"),
                       "PlugIns/Share.appex")
        XCTAssertEqual(BuildFingerprint.item(for: "Payload/Foo.app/en.lproj/Localizable.strings"),
                       "en.lproj")
        // Directory markers and things outside the app say nothing.
        XCTAssertNil(BuildFingerprint.item(for: "Payload/Foo.app/"))
        XCTAssertNil(BuildFingerprint.item(for: "Payload/"))
        XCTAssertNil(BuildFingerprint.item(for: "META-INF/x"))
    }

    func testOnlyLibrariesAreKept() throws {
        let fingerprint = try XCTUnwrap(BuildFingerprint.make(entries: [
            entry("Payload/Foo.app/Foo"),
            entry("Payload/Foo.app/Frameworks/A.dylib"),
            entry("Payload/Foo.app/Frameworks/B.framework/B"),
            entry("Payload/Foo.app/Frameworks/B.framework/Info.plist"),
            entry("Payload/Foo.app/Assets.car"),
            entry("Payload/Foo.app/en.lproj/Localizable.strings"),
        ], contentLength: 1))

        XCTAssertEqual(fingerprint.libraries, ["Frameworks/A.dylib", "Frameworks/B.framework"])
    }

    func testAnArchiveWithoutAnAppHasNoFingerprint() {
        XCTAssertNil(BuildFingerprint.make(entries: [entry("readme.txt")], contentLength: 1))
    }

    /// Two uploads of one file are the same file, however the packer happened
    /// to order the archive.
    func testTheDigestIgnoresEntryOrder() throws {
        let a = entry("Payload/Foo.app/A", crc: 1, size: 10)
        let b = entry("Payload/Foo.app/B", crc: 2, size: 20)

        let forward = try XCTUnwrap(BuildFingerprint.make(entries: [a, b], contentLength: 1))
        let backward = try XCTUnwrap(BuildFingerprint.make(entries: [b, a], contentLength: 1))
        XCTAssertEqual(forward.digest, backward.digest)
    }

    func testTheDigestChangesWhenAFileDoes() throws {
        let before = try XCTUnwrap(BuildFingerprint.make(
            entries: [entry("Payload/Foo.app/A", crc: 1, size: 10)], contentLength: 1))
        let after = try XCTUnwrap(BuildFingerprint.make(
            entries: [entry("Payload/Foo.app/A", crc: 2, size: 10)], contentLength: 1))
        XCTAssertNotEqual(before.digest, after.digest)
    }

    func testDisplayNames() {
        XCTAssertEqual(BuildFingerprint.displayName(ofLibrary: "Frameworks/YTLite.dylib"), "YTLite")
        XCTAssertEqual(BuildFingerprint.displayName(ofLibrary: "Frameworks/Alderis.framework"), "Alderis")
        XCTAssertEqual(BuildFingerprint.displayName(ofLibrary: "root.dylib"), "root")
    }
}

// MARK: - Grouping

final class ModGroupingTests: XCTestCase {

    private let source = UUID()
    private var counter = 0

    /// One listing carrying one version, named and annotated however the
    /// test likes - the point of most of these is that neither matters.
    private func listing(name: String = "YouTube",
                         note: String? = nil,
                         version: String = "21.0.0",
                         date: TimeInterval = 0,
                         source repo: String = "Repo") -> (BrowseApp, URL) {
        counter += 1
        let url = URL(string: "https://example.com/build\(counter).ipa")!
        let build = AltAppVersion(version: version,
                                  date: Date(timeIntervalSince1970: date),
                                  localizedDescription: note,
                                  downloadURL: url,
                                  size: 1_000)
        let app = AltApp(name: name, bundleIdentifier: "com.google.ios.youtube", versions: [build])
        return (BrowseApp(app: app, sourceID: source, sourceName: repo, rowID: UUID()), url)
    }

    private func fingerprint(_ libraries: [String], digest: String? = nil) -> BuildFingerprint {
        BuildFingerprint(libraries: libraries.map { "Frameworks/\($0).dylib" }.sorted(),
                         digest: digest ?? UUID().uuidString,
                         entryCount: 1,
                         contentLength: 1)
    }

    private func groups(_ builds: [(BrowseApp, [String])]) -> [ModGroup] {
        var fingerprints: [String: BuildFingerprint] = [:]
        for (listing, libraries) in builds {
            fingerprints[listing.app.versions[0].downloadURL.absoluteString] = fingerprint(libraries)
        }
        return ModCatalog.groups(for: builds.map(\.0), fingerprints: fingerprints)
    }

    func testBuildsCarryingTheSameTweaksAreOneMod() {
        let result = groups([
            (listing(version: "21.1").0, ["YTLite", "YouPiP"]),
            (listing(version: "21.2").0, ["YTLite", "YouPiP"]),
            (listing(version: "21.3").0, ["YTKACE"]),
        ])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.map(\.builds.count).sorted(), [1, 2])
    }

    /// The point of the whole approach: names and notes do not decide it.
    func testNamesAndNotesDoNotAffectGrouping() {
        let result = groups([
            (listing(name: "YouTube", note: "@alice | built for you").0, ["YTLite"]),
            (listing(name: "Totally Different Name", note: "Variant: something else").0, ["YTLite"]),
            (listing(name: "YouTube", note: nil).0, ["YTLite"]),
        ])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].builds.count, 3)
    }

    /// Libraries nearly every build carries are the app's own, and every mod
    /// is described by what it adds beyond them.
    func testCommonLibrariesAreNotWhatDistinguishesAMod() {
        let result = groups([
            (listing().0, ["Base", "A"]),
            (listing().0, ["Base", "A"]),
            (listing().0, ["Base", "B"]),
            (listing().0, ["Base", "B"]),
            (listing().0, ["Base", "B"]),
        ])

        XCTAssertEqual(result.count, 2)
        for group in result {
            XCTAssertFalse(group.tweaks.contains("Base"))
        }
        XCTAssertEqual(Set(result.flatMap(\.tweaks)), ["A", "B"])
    }

    /// Two builds sharing a library is as likely to be the mod as the app, so
    /// with so few there is nothing to call common.
    func testNothingIsCommonAmongTwoBuilds() {
        let result = groups([
            (listing().0, ["Shared", "A"]),
            (listing().0, ["Shared", "B"]),
        ])
        XCTAssertTrue(result.allSatisfy { $0.tweaks.contains("Shared") })
    }

    func testTheRarestTweakLeadsTheLabel() {
        let result = groups([
            (listing().0, ["Common", "Distinctive"]),
            (listing().0, ["Common"]),
            (listing().0, ["Other"]),
        ])
        let named = result.first { $0.tweaks.contains("Distinctive") }
        XCTAssertEqual(named?.tweaks.first, "Distinctive")
    }

    func testLabelsCountWhatTheyDoNotSpellOut() {
        XCTAssertEqual(ModCatalog.label(for: ["A", "B"]), "A, B")
        XCTAssertEqual(ModCatalog.label(for: ["A", "B", "C", "D", "E"]), "A, B, C +2")
        XCTAssertEqual(ModCatalog.label(for: []), "Base build")
    }

    func testIdenticalFilesCollapseAndRememberTheirCopies() {
        let first = listing(version: "21.1", date: 200)
        let copy = listing(version: "21.1", date: 100)
        var fingerprints: [String: BuildFingerprint] = [:]
        fingerprints[first.1.absoluteString] = fingerprint(["A"], digest: "same")
        fingerprints[copy.1.absoluteString] = fingerprint(["A"], digest: "same")

        let result = ModCatalog.groups(for: [first.0, copy.0], fingerprints: fingerprints)

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].builds.count, 1)

        // A selection that named the copy still finds its way to the survivor.
        let survivor = result[0].builds[0]
        let copyID = ModBuild(listing: copy.0, version: copy.0.app.versions[0]).id
        XCTAssertTrue(survivor.answers(to: copyID))
        XCTAssertEqual(survivor.duplicateIDs.count, 1)
    }

    /// A build whose contents are unknown is grouped by name and says so,
    /// rather than being presented as identified.
    func testUnreadBuildsAreMarkedAsSuch() {
        let read = listing()
        let unread = listing(name: "YouTube Plus")
        let fingerprints = [read.1.absoluteString: fingerprint(["A"])]

        let result = ModCatalog.groups(for: [read.0, unread.0], fingerprints: fingerprints)

        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(result[0].contentsRead, "identified mods lead")
        XCTAssertFalse(result[1].contentsRead)
    }

    /// What a remembered choice is stored against. If the same mod got a
    /// different key as more builds were read, "last time you chose X" would
    /// quietly stop working the moment a repository published one more build.
    func testAModsKeyDoesNotChangeWhenMoreBuildsAreRead() {
        let mod = (0..<3).map { _ in listing().0 }
        let neighbours = (0..<2).map { _ in listing().0 }

        func key(withExtra extra: [BrowseApp]) -> String? {
            let built = mod.map { ($0, ["Shared", "Tweak"]) }
                + neighbours.map { ($0, ["Shared", "Elsewhere"]) }
                + extra.map { ($0, ["Unrelated"]) }
            return groups(built).first { $0.tweaks.contains("Tweak") }?.key
        }

        // Five builds: "Shared" is in all of them, so it is the app's own and
        // the mod is described by "Tweak" alone.
        let early = key(withExtra: [])
        // Three more builds that lack "Shared": it is now in 5 of 8, no longer
        // common, and the mod is suddenly described by it as well.
        let later = key(withExtra: (0..<3).map { _ in listing().0 })

        XCTAssertNotNil(early)
        XCTAssertEqual(early, later, "the same mod was given a different key")
    }

    /// "Common" is per repository. A library every build in one repository has
    /// is not common ground just because another repository's builds lack it.
    func testRepositoriesAreGroupedSeparately() {
        let result = groups([
            (listing(source: "One").0, ["A"]),
            (listing(source: "Two").0, ["A"]),
        ])
        XCTAssertEqual(Set(result.map(\.repoName)), ["One", "Two"])
        XCTAssertEqual(result.count, 2)
    }
}
