//
//  DeltaTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class DeltaTests: XCTestCase {

    private func roundTrip(old: Data, new: Data, blockSize: UInt32 = 16) throws {
        let delta = DeltaBuilder.build(old: old, new: new, blockSize: blockSize)
        let encoded = delta.encoded()
        let decoded = try Delta.decode(encoded)
        XCTAssertEqual(decoded, delta)
        let patched = try DeltaPatcher.apply(old: old, delta: encoded)
        XCTAssertEqual(patched, new)
    }

    func testIdenticalFiles() throws {
        let data = Data("the quick brown fox jumps over the lazy dog, repeated for length".utf8)
        try roundTrip(old: data, new: data)
    }

    func testSmallLocalizedChange() throws {
        var new = Data("AAAAAAAAAAAAAAAABBBBBBBBBBBBBBBBCCCCCCCCCCCCCCCCDDDDDDDDDDDDDDDD".utf8)
        let old = new
        new.replaceSubrange(new.index(new.startIndex, offsetBy: 20)..<new.index(new.startIndex, offsetBy: 24),
                            with: Data("ZZZZ".utf8))
        try roundTrip(old: old, new: new)
    }

    func testAppendedTail() throws {
        let old = Data("AAAAAAAAAAAAAAAABBBBBBBBBBBBBBBB".utf8)
        let new = old + Data("CCCCCCCCCCCCCCCCDDDD".utf8)
        try roundTrip(old: old, new: new)
    }

    func testTruncatedTail() throws {
        let old = Data("AAAAAAAAAAAAAAAABBBBBBBBBBBBBBBBCCCCCCCCCCCCCCCC".utf8)
        let new = old.prefix(20)
        try roundTrip(old: old, new: Data(new))
    }

    func testCompletelyDifferentContent() throws {
        let old = Data("AAAAAAAAAAAAAAAABBBBBBBBBBBBBBBB".utf8)
        let new = Data("1111111111111111222222222222222222".utf8)
        try roundTrip(old: old, new: new)
    }

    func testEmptyOldFile() throws {
        try roundTrip(old: Data(), new: Data("hello world".utf8))
    }

    func testEmptyNewFile() throws {
        try roundTrip(old: Data("hello world".utf8), new: Data())
    }

    func testBothEmpty() throws {
        try roundTrip(old: Data(), new: Data())
    }

    func testOldSizeMismatchThrows() throws {
        let old = Data("AAAAAAAAAAAAAAAABBBBBBBBBBBBBBBB".utf8)
        let new = Data("AAAAAAAAAAAAAAAACCCCCCCCCCCCCCCC".utf8)
        let delta = DeltaBuilder.build(old: old, new: new, blockSize: 16)
        let wrongOld = old + Data("extra".utf8)
        XCTAssertThrowsError(try DeltaPatcher.apply(old: wrongOld, delta: delta.encoded())) { error in
            guard case DeltaFormatError.oldSizeMismatch = error else {
                return XCTFail("expected oldSizeMismatch, got \(error)")
            }
        }
    }

    func testBadMagicThrows() {
        XCTAssertThrowsError(try Delta.decode(Data("nope-this-is-not-a-delta-file-at-all".utf8))) { error in
            guard case DeltaFormatError.badMagic = error else {
                return XCTFail("expected badMagic, got \(error)")
            }
        }
    }
}
