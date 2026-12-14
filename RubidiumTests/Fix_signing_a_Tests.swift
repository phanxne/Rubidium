import XCTest
@testable import Rubidium

final class Fix_signing_a_Tests: XCTestCase {

    private func header(name: String, size: String, type: UInt8 = UInt8(ascii: "0")) -> Data {
        var block = Data(count: 512)
        block.replaceSubrange(0..<name.utf8.count, with: Array(name.utf8))
        block.replaceSubrange(124..<(124 + size.utf8.count), with: Array(size.utf8))
        block[156] = type
        return block
    }

    func testNegativeTarSizeDoesNotTrap() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var tar = header(name: "evil.dylib", size: "-0000000001")
        tar.append(Data(count: 1024))
        try Tar.extract(tar, into: root)

        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(contents.isEmpty)
        XCTAssertTrue(Tar.readControlFile(tar).isEmpty)
    }

    func testEvictionPrefersUnconfirmedOwnerAndClearsSeen() {
        let suite = "fix-signing-a-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        for i in 0..<DetectionMarker.poolSize {
            DetectionMarker.slot(for: "app.\(i)", defaults: defaults)
            DetectionMarker.claim("app.\(i)", defaults: defaults)
        }
        // Slot 0 is confirmed installed; slot 1 was never seen.
        DetectionMarker.markSeen("app.0", defaults: defaults)

        let slot = DetectionMarker.slot(for: "app.new", defaults: defaults)
        XCTAssertEqual(slot, 1)
        DetectionMarker.claim("app.new", defaults: defaults)
        XCTAssertNotNil(DetectionMarker.assignedSlot(for: "app.0", defaults: defaults))
        XCTAssertNil(DetectionMarker.assignedSlot(for: "app.1", defaults: defaults))
    }

    func testPreviewDoesNotReserve() {
        let suite = "fix-signing-a-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        _ = DetectionMarker.previewScheme(for: "app.dry", defaults: defaults)
        XCTAssertNil(DetectionMarker.assignedSlot(for: "app.dry", defaults: defaults))
    }
}
