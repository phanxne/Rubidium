//
//  CarColorPatcherTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class CarColorPatcherTests: XCTestCase {

    /// Builds a synthetic byte blob shaped like one `csicolor` record:
    /// 'COLR' tag (LE encoding of 0x434F4C52), version 0, colorSpaceID,
    /// numberOfComponents, then that many LE doubles.
    private func makeColorRecord(colorSpaceID: UInt32 = 0,
                                  components: [Double]) -> Data {
        var data = Data()
        data.append(contentsOf: [0x52, 0x4C, 0x4F, 0x43]) // 'COLR' tag bytes
        data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: colorSpaceID.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(components.count).littleEndian) { Array($0) })
        for component in components {
            data.append(contentsOf: withUnsafeBytes(of: component.bitPattern.littleEndian) { Array($0) })
        }
        return data
    }

    func testFindsAndChangesASingleRecord() {
        var data = makeColorRecord(components: [0.1, 0.2, 0.3, 1.0])
        let original = data

        let changed = CarColorPatcher.randomizeColors(in: &data)

        XCTAssertEqual(changed, 1)
        XCTAssertNotEqual(data, original)
        XCTAssertEqual(data.count, original.count)
    }

    func testLeavesAlphaUntouched() {
        var data = makeColorRecord(components: [0.1, 0.2, 0.3, 0.777])
        CarColorPatcher.randomizeColors(in: &data)

        let alphaBytes = data.suffix(8)
        let alpha = alphaBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        let expected = Double(0.777).bitPattern

        XCTAssertEqual(UInt64(littleEndian: alpha), expected)
    }

    func testLeavesSurroundingBytesUntouched() {
        var data = Data([0xDE, 0xAD, 0xBE, 0xEF])
        data.append(makeColorRecord(components: [0.1, 0.2, 0.3, 1.0]))
        data.append(contentsOf: [0xCA, 0xFE, 0xBA, 0xBE])

        CarColorPatcher.randomizeColors(in: &data)

        XCTAssertEqual(data.prefix(4), Data([0xDE, 0xAD, 0xBE, 0xEF]))
        XCTAssertEqual(data.suffix(4), Data([0xCA, 0xFE, 0xBA, 0xBE]))
    }

    func testRejectsNonZeroVersion() {
        var data = Data()
        data.append(contentsOf: [0x52, 0x4C, 0x4F, 0x43])
        data.append(contentsOf: withUnsafeBytes(of: UInt32(7).littleEndian) { Array($0) }) // bad version
        data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(4).littleEndian) { Array($0) })
        data.append(contentsOf: [UInt8](repeating: 0, count: 32))

        let changed = CarColorPatcher.randomizeColors(in: &data)
        XCTAssertEqual(changed, 0)
    }

    func testRejectsImplausibleComponentCount() {
        var data = Data()
        data.append(contentsOf: [0x52, 0x4C, 0x4F, 0x43])
        data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(999).littleEndian) { Array($0) }) // implausible

        let changed = CarColorPatcher.randomizeColors(in: &data)
        XCTAssertEqual(changed, 0)
    }

    func testFindsMultipleRecords() {
        var data = makeColorRecord(components: [0.1, 0.2, 0.3, 1.0])
        data.append(makeColorRecord(components: [0.5, 0.5, 0.5, 1.0]))

        let changed = CarColorPatcher.randomizeColors(in: &data)
        XCTAssertEqual(changed, 2)
    }

    func testTruncatedRecordNearEndOfFileIsIgnored() {
        var data = Data([0x00, 0x00])
        data.append(contentsOf: [0x52, 0x4C, 0x4F, 0x43]) // tag with no room for the rest
        let changed = CarColorPatcher.randomizeColors(in: &data)
        XCTAssertEqual(changed, 0)
    }
}
