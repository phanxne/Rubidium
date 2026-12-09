//
//  BridgeTests.swift
//  RubidiumTests
//
//  Verifies the riskiest part of the build: that zsign's renamed main() is
//  reachable, that its output actually reaches us through the pipe, and that
//  the archive round-trip preserves what a .app bundle depends on.
//
//  Run these before touching the UI. If testZsignRespondsToVersionFlag fails,
//  the -Dmain=zsign_main rename or the OpenSSL link is wrong and nothing
//  downstream can work.
//

import XCTest
@testable import Rubidium

final class BridgeTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("RubidiumTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: - zsign reachability

    /// The load-bearing smoke test: zsign_main is linked, runs, and its stdout
    /// reaches the log callback.
    func testZsignRespondsToVersionFlag() async throws {
        let log = ZsignLog()

        // -v exits non-zero on some builds; the point is that it produced output.
        try? await ZsignBridge.run(arguments: ["-v"], log: log)

        let output = log.text
        XCTAssertFalse(output.isEmpty,
                       "zsign produced no output - the stdout redirect or the "
                       + "-Dmain=zsign_main rename is not working.")
    }

    /// zsign colours its messages for a terminal. The log is shown as plain text,
    /// where the colour codes read as stray "[33m" characters.
    func testLogLinesHaveNoTerminalColourCodes() async throws {
        let log = ZsignLog()
        let missing = scratch.appendingPathComponent("missing.ipa").path
        try? await ZsignBridge.run(arguments: [missing], log: log)

        XCTAssertFalse(log.text.isEmpty)
        XCTAssertFalse(log.text.contains("\u{1B}"), "colour codes reached the log: \(log.text.debugDescription)")
    }

    /// Two runs in a row must both parse their arguments. This catches a stale
    /// getopt `optind`, which silently makes every sign after the first a no-op.
    func testZsignArgumentParsingResetsBetweenRuns() async throws {
        let first = ZsignLog()
        try? await ZsignBridge.run(arguments: ["-v"], log: first)

        let second = ZsignLog()
        try? await ZsignBridge.run(arguments: ["-v"], log: second)

        XCTAssertFalse(second.text.isEmpty,
                       "The second zsign invocation produced no output - getopt state "
                       + "is leaking between runs.")
    }

    // MARK: - Archive round-trip

    func testZipUnzipPreservesExecutableBitAndSymlinks() async throws {
        let source = scratch.appendingPathComponent("source", isDirectory: true)
        let nested = source.appendingPathComponent("Frameworks", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let executable = source.appendingPathComponent("MainBinary")
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: executable.path)

        let resource = nested.appendingPathComponent("data.bin")
        try Data(repeating: 0xAB, count: 4096).write(to: resource)

        let link = source.appendingPathComponent("Current")
        try FileManager.default.createSymbolicLink(atPath: link.path,
                                                   withDestinationPath: "Frameworks")

        let archive = scratch.appendingPathComponent("out.zip")
        try await ZsignBridge.zip(directory: source, to: archive)

        let restored = scratch.appendingPathComponent("restored", isDirectory: true)
        try await ZsignBridge.unzip(archive: archive, into: restored)

        // Executable bit survives - without this a signed app crashes on launch.
        let restoredExecutable = restored.appendingPathComponent("MainBinary")
        let attributes = try FileManager.default.attributesOfItem(atPath: restoredExecutable.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        XCTAssertTrue(mode & 0o111 != 0, "Executable bit was lost in the archive round-trip.")

        // Symlink stays a symlink rather than becoming a regular file.
        let restoredLink = restored.appendingPathComponent("Current")
        let linkAttributes = try FileManager.default
            .attributesOfItem(atPath: restoredLink.path)
        XCTAssertEqual(linkAttributes[.type] as? FileAttributeType, .typeSymbolicLink,
                       "Symlink was flattened into a regular file.")

        // Contents survive intact.
        let restoredResource = restored
            .appendingPathComponent("Frameworks/data.bin")
        XCTAssertEqual(try Data(contentsOf: restoredResource).count, 4096)
    }

    // MARK: - Info.plist extraction

    func testInfoPlistIsReadFromAppBundleNotNestedBundles() async throws {
        // Build a miniature IPA whose app extension carries a *different*
        // bundle ID, to prove the reader picks the app's own Info.plist.
        let root = scratch.appendingPathComponent("ipa", isDirectory: true)
        let app = root.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        let plugin = app.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)

        try writePlist(["CFBundleIdentifier": "com.example.demo",
                        "CFBundleDisplayName": "Demo",
                        "CFBundleShortVersionString": "2.5"],
                       to: app.appendingPathComponent("Info.plist"))

        try writePlist(["CFBundleIdentifier": "com.example.demo.widget"],
                       to: plugin.appendingPathComponent("Info.plist"))

        let archive = scratch.appendingPathComponent("demo.ipa")
        try await ZsignBridge.zip(directory: root, to: archive)

        let metadata = try IPAMetadataReader.read(ipa: archive)
        XCTAssertEqual(metadata.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(metadata.displayName, "Demo")
        XCTAssertEqual(metadata.version, "2.5")
    }

    // MARK: - Helpers

    private func writePlist(_ dictionary: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary,
                                                      format: .xml,
                                                      options: 0)
        try data.write(to: url)
    }
}
