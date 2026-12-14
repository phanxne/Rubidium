//
//  TweakPipelineTests.swift
//  RubidiumTests
//
//  Coverage for .deb unpacking - the one piece of Phase 4 that parses a binary
//  format by hand and is therefore worth testing properly.
//
//  Archives are built in memory rather than checked in as fixtures, so the tests
//  state what a valid archive looks like instead of hiding it in a blob.
//

import Compression
import XCTest
@testable import Rubidium

// MARK: - Builders

enum ArchiveBuilder {

    /// One tar entry.
    struct Entry {
        var name: String
        var contents: Data
        var mode: Int = 0o644
        var typeFlag: UInt8 = UInt8(ascii: "0")
        var linkName: String = ""

        static func file(_ name: String, _ text: String, mode: Int = 0o644) -> Entry {
            Entry(name: name, contents: Data(text.utf8), mode: mode)
        }

        static func directory(_ name: String) -> Entry {
            Entry(name: name, contents: Data(), mode: 0o755, typeFlag: UInt8(ascii: "5"))
        }
    }

    static func tar(_ entries: [Entry]) -> Data {
        var output = Data()
        for entry in entries {
            output.append(header(for: entry))
            output.append(entry.contents)
            let padding = (512 - entry.contents.count % 512) % 512
            output.append(Data(count: padding))
        }
        output.append(Data(count: 1024))    // two zero blocks terminate
        return output
    }

    private static func header(for entry: Entry) -> Data {
        var header = [UInt8](repeating: 0, count: 512)

        func write(_ text: String, at offset: Int, width: Int) {
            for (index, byte) in Array(text.utf8).prefix(width - 1).enumerated() {
                header[offset + index] = byte
            }
        }

        write(entry.name, at: 0, width: 100)
        write(String(format: "%07o", entry.mode), at: 100, width: 8)
        write("0000000", at: 108, width: 8)                                   // uid
        write("0000000", at: 116, width: 8)                                   // gid
        write(String(format: "%011o", entry.contents.count), at: 124, width: 12)
        write("00000000000", at: 136, width: 12)                              // mtime
        header[156] = entry.typeFlag
        write(entry.linkName, at: 157, width: 100)
        write("ustar", at: 257, width: 6)
        write("00", at: 263, width: 3)

        // The checksum is computed with its own field read as spaces.
        for index in 148..<156 { header[index] = 0x20 }
        let checksum = header.reduce(0) { $0 + Int($1) }
        write(String(format: "%06o", checksum), at: 148, width: 8)
        header[154] = 0
        header[155] = 0x20

        return Data(header)
    }

    /// Wraps raw DEFLATE in a gzip member.
    static func gzip(_ data: Data) -> Data {
        var output = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
        output.append(deflate(data))
        output.append(Data(count: 8))       // CRC32 + ISIZE, unread by the inflater
        return output
    }

    /// gzip with FNAME and FEXTRA set, to exercise the optional-field skipping.
    static func gzipWithOptionalFields(_ data: Data, filename: String) -> Data {
        var output = Data([0x1F, 0x8B, 0x08, 0x04 | 0x08, 0, 0, 0, 0, 0x00, 0x03])
        output.append(contentsOf: [0x04, 0x00, 0xAA, 0xBB, 0xCC, 0xDD])   // FEXTRA
        output.append(Data(filename.utf8))
        output.append(0)                                                   // FNAME
        output.append(deflate(data))
        output.append(Data(count: 8))
        return output
    }

    static func ar(_ members: [(name: String, data: Data)]) -> Data {
        var output = Data("!<arch>\n".utf8)

        for member in members {
            var header = [UInt8](repeating: 0x20, count: 60)
            func write(_ text: String, at offset: Int, width: Int) {
                for (index, byte) in Array(text.utf8).prefix(width).enumerated() {
                    header[offset + index] = byte
                }
            }
            write(member.name, at: 0, width: 16)
            write("0", at: 16, width: 12)                       // mtime
            write("0", at: 28, width: 6)                        // uid
            write("0", at: 34, width: 6)                        // gid
            write("100644", at: 40, width: 8)
            write(String(member.data.count), at: 48, width: 10)
            header[58] = 0x60
            header[59] = 0x0A

            output.append(Data(header))
            output.append(member.data)
            if member.data.count % 2 == 1 { output.append(0x0A) }
        }
        return output
    }

    private static func deflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else { return Data() }
        defer { compression_stream_destroy(stream) }

        let bufferSize = 64 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destination.deallocate() }

        var output = Data()
        var status = COMPRESSION_STATUS_OK

        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            repeat {
                stream.pointee.dst_ptr = destination
                stream.pointee.dst_size = bufferSize
                status = compression_stream_process(
                    stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 { output.append(destination, count: produced) }
            } while status == COMPRESSION_STATUS_OK
        }
        return output
    }
}

// MARK: - Decompressor

final class DecompressorTests: XCTestCase {

    func testDetectsGzip() {
        XCTAssertEqual(CompressionFormat.detect(Data([0x1F, 0x8B, 0x08, 0x00])), .gzip)
    }

    func testDetectsXZ() {
        XCTAssertEqual(CompressionFormat.detect(Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])), .xz)
    }

    func testDetectsBzip2() {
        XCTAssertEqual(CompressionFormat.detect(Data("BZh9".utf8)), .bzip2)
    }

    func testUncompressedDataPassesThrough() throws {
        let plain = Data("not compressed at all".utf8)
        XCTAssertEqual(try Decompressor.decompress(plain), plain)
    }

    func testGzipRoundTrip() throws {
        // Long enough that DEFLATE actually has something to do.
        let original = Data(String(repeating: "tweak payload ", count: 500).utf8)
        let decoded = try Decompressor.decompress(ArchiveBuilder.gzip(original))
        XCTAssertEqual(decoded, original)
    }

    /// FNAME and FEXTRA are common in real .deb payloads and shift the start of
    /// the DEFLATE stream, so skipping them wrongly corrupts everything after.
    func testGzipWithOptionalHeaderFields() throws {
        let original = Data(String(repeating: "abcdefgh", count: 200).utf8)
        let wrapped = ArchiveBuilder.gzipWithOptionalFields(original, filename: "data.tar")
        XCTAssertEqual(try Decompressor.decompress(wrapped), original)
    }

    func testBzip2IsRejectedRatherThanMisread() {
        XCTAssertThrowsError(try Decompressor.decompress(Data("BZh9payload".utf8)))
    }

    func testTruncatedGzipHeaderThrows() {
        XCTAssertThrowsError(try Decompressor.decompress(Data([0x1F, 0x8B, 0x08, 0x00])))
    }
}

// MARK: - Tar

final class TarTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tar-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testExtractsFilesAndDirectories() throws {
        let tar = ArchiveBuilder.tar([
            .directory("./Library/"),
            .file("./Library/note.txt", "hello")
        ])
        try Tar.extract(tar, into: root)

        let note = root.appendingPathComponent("Library/note.txt")
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "hello")
    }

    /// A dylib extracted without its executable bit produces an app that
    /// installs and then crashes on launch.
    func testPreservesExecutableBit() throws {
        let tar = ArchiveBuilder.tar([
            .file("./usr/lib/tweak.dylib", "MACHO", mode: 0o755)
        ])
        try Tar.extract(tar, into: root)

        let dylib = root.appendingPathComponent("usr/lib/tweak.dylib")
        let mode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: dylib.path)[.posixPermissions]
                as? NSNumber)
        XCTAssertEqual(mode.uint16Value & 0o111, 0o111)
    }

    func testRejectsPathTraversal() throws {
        let tar = ArchiveBuilder.tar([
            .file("../escaped.txt", "should not exist"),
            .file("./kept.txt", "should exist")
        ])
        try Tar.extract(tar, into: root)

        let escaped = root.deletingLastPathComponent().appendingPathComponent("escaped.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: escaped.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("kept.txt").path))
    }

    /// GNU long names arrive as a separate 'L' entry whose body names the entry
    /// that follows it.
    func testGNULongName() throws {
        let longName = "./Library/MobileSubstrate/DynamicLibraries/"
            + String(repeating: "a", count: 120) + ".dylib"

        var entries: [ArchiveBuilder.Entry] = []
        entries.append(ArchiveBuilder.Entry(name: "././@LongLink",
                                           contents: Data((longName + "\0").utf8),
                                           mode: 0o644,
                                           typeFlag: UInt8(ascii: "L")))
        entries.append(ArchiveBuilder.Entry(name: String(longName.prefix(99)),
                                           contents: Data("payload".utf8)))

        try Tar.extract(ArchiveBuilder.tar(entries), into: root)

        let expected = root.appendingPathComponent(
            String(longName.dropFirst(2)))
        XCTAssertEqual(try String(contentsOf: expected, encoding: .utf8), "payload")
    }

    func testReadsControlFields() {
        let tar = ArchiveBuilder.tar([
            .file("./control", "Package: com.example.tweak\nName: Example\nVersion: 1.2.3\n"
                             + "Description: folded\n and continued\n")
        ])
        let fields = Tar.readControlFile(tar)

        XCTAssertEqual(fields["Package"], "com.example.tweak")
        XCTAssertEqual(fields["Name"], "Example")
        XCTAssertEqual(fields["Version"], "1.2.3")
        // Continuation lines are not fields and must not become one.
        XCTAssertNil(fields["and continued"])
    }
}

// MARK: - Deb

final class DebExtractorTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("deb-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// The unpacking must not hold the main actor, or a large package freezes
    /// the interface.
    @MainActor
    func testImportLeavesTheMainActorFreeWhileUnpacking() async throws {
        let store = TweakStore()
        let deb = try makeDeb()

        var mainActorRan = false
        Task { @MainActor in mainActorRan = true }
        let tweak = try await store.importTweak(from: deb)
        defer { store.delete(tweak) }

        XCTAssertTrue(mainActorRan, "Nothing else ran on the main actor during the import")
        XCTAssertEqual(tweak.dylibPaths, ["example.dylib"])
        XCTAssertTrue(tweak.isPresent)
        XCTAssertEqual(store.tweaks.first, tweak)
    }

    private func makeDeb(dylibs: [String] = ["example.dylib"],
                         includeFilterPlist: Bool = true) throws -> URL {
        var entries: [ArchiveBuilder.Entry] = []
        for name in dylibs {
            entries.append(.file("./Library/MobileSubstrate/DynamicLibraries/\(name)",
                                 "MACHO-\(name)", mode: 0o755))
        }
        if includeFilterPlist {
            entries.append(.file("./Library/MobileSubstrate/DynamicLibraries/example.plist",
                                 "<plist/>"))
        }

        let control = ArchiveBuilder.tar([
            .file("./control", "Package: com.example.tweak\nName: Example Tweak\n"
                             + "Version: 2.0.1\nArchitecture: iphoneos-arm64\n")
        ])

        let deb = ArchiveBuilder.ar([
            (name: "debian-binary", data: Data("2.0\n".utf8)),
            (name: "control.tar.gz", data: ArchiveBuilder.gzip(control)),
            (name: "data.tar.gz", data: ArchiveBuilder.gzip(ArchiveBuilder.tar(entries)))
        ])

        let url = scratch.appendingPathComponent("example.deb")
        try deb.write(to: url)
        return url
    }

    func testExtractsDylibsAndMetadata() throws {
        let package = try DebExtractor.extract(deb: try makeDeb(), into: scratch)

        XCTAssertEqual(package.identifier, "com.example.tweak")
        XCTAssertEqual(package.name, "Example Tweak")
        XCTAssertEqual(package.version, "2.0.1")
        XCTAssertEqual(package.dylibs.count, 1)
        XCTAssertEqual(package.dylibs.first?.lastPathComponent, "example.dylib")
        XCTAssertEqual(package.filterPlists.count, 1)
    }

    func testFindsEveryDylib() throws {
        let deb = try makeDeb(dylibs: ["a.dylib", "b.dylib", "c.dylib"])
        let package = try DebExtractor.extract(deb: deb, into: scratch)

        XCTAssertEqual(package.dylibs.map(\.lastPathComponent), ["a.dylib", "b.dylib", "c.dylib"])
    }

    /// A package with no dylib cannot be injected, and saying so at import time
    /// is far better than failing mid-sign.
    func testPackageWithoutDylibsThrows() throws {
        let data = ArchiveBuilder.tar([.file("./usr/share/doc/readme", "nothing here")])
        let deb = ArchiveBuilder.ar([
            (name: "debian-binary", data: Data("2.0\n".utf8)),
            (name: "data.tar.gz", data: ArchiveBuilder.gzip(data))
        ])
        let url = scratch.appendingPathComponent("empty.deb")
        try deb.write(to: url)

        XCTAssertThrowsError(try DebExtractor.extract(deb: url, into: scratch))
    }

    func testNonArchiveThrows() throws {
        let url = scratch.appendingPathComponent("bogus.deb")
        try Data("this is not an ar archive".utf8).write(to: url)

        XCTAssertThrowsError(try DebExtractor.extract(deb: url, into: scratch))
    }
}
