//
//  TiltMathTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class TiltMathTests: XCTestCase {

    func testFlatIsZero() {
        XCTAssertEqual(TiltMath.maxTiltDegrees(roll: 0, pitch: 0), 0)
    }

    func testTakesTheWorseAxis() {
        // 0.1 rad pitch is bigger than 0.05 rad roll, so pitch decides it.
        let degrees = TiltMath.maxTiltDegrees(roll: 0.05, pitch: 0.1)
        XCTAssertEqual(degrees, 0.1 * 180 / .pi, accuracy: 0.0001)
    }

    func testSignDoesNotCancelOut() {
        // A phone tilted -20° one way is exactly as tilted as +20° the other.
        let negative = TiltMath.maxTiltDegrees(roll: -0.35, pitch: 0)
        let positive = TiltMath.maxTiltDegrees(roll: 0.35, pitch: 0)
        XCTAssertEqual(negative, positive, accuracy: 0.0001)
    }

    func test90DegreesRoll() {
        XCTAssertEqual(TiltMath.maxTiltDegrees(roll: .pi / 2, pitch: 0), 90, accuracy: 0.0001)
    }
}

final class SignCancelFlagTests: XCTestCase {

    func testStartsUntripped() {
        XCTAssertFalse(SignCancelFlag().isTripped)
    }

    func testTripIsSticky() {
        let flag = SignCancelFlag()
        flag.trip()
        XCTAssertTrue(flag.isTripped)
        flag.trip()
        XCTAssertTrue(flag.isTripped)
    }

    func testTripFromAnotherQueueIsVisible() {
        let flag = SignCancelFlag()
        let expectation = expectation(description: "tripped off-thread")
        DispatchQueue.global().async {
            flag.trip()
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1)
        XCTAssertTrue(flag.isTripped)
    }
}
