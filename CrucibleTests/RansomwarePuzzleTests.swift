//
//  RansomwarePuzzleTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class RansomwarePuzzleTests: XCTestCase {

    private func allOff() -> [Bool] { Array(repeating: false, count: RansomwarePuzzle.cellCount) }

    func testStartsUnsolved() {
        var pattern = allOff()
        pattern[0] = true
        let puzzle = RansomwarePuzzle(pattern: pattern)
        XCTAssertFalse(puzzle.isSolved)
    }

    func testTogglingExactPatternSolves() {
        var pattern = allOff()
        pattern[0] = true
        pattern[3] = true
        pattern[24] = true

        var puzzle = RansomwarePuzzle(pattern: pattern)
        puzzle.toggle(0)
        puzzle.toggle(3)
        puzzle.toggle(24)

        XCTAssertTrue(puzzle.isSolved)
    }

    func testToggleIsABitFlip() {
        var puzzle = RansomwarePuzzle(pattern: allOff())
        puzzle.toggle(5)
        XCTAssertTrue(puzzle.drawn[5])
        puzzle.toggle(5)
        XCTAssertFalse(puzzle.drawn[5])
    }

    func testResetClearsDrawnNotPattern() {
        var pattern = allOff()
        pattern[1] = true
        var puzzle = RansomwarePuzzle(pattern: pattern)
        puzzle.toggle(1)
        puzzle.toggle(2)
        puzzle.reset()

        XCTAssertEqual(puzzle.drawn, allOff())
        XCTAssertEqual(puzzle.pattern, pattern)
    }

    func testMatchingCellsCountsAgreementIncludingBlanks() {
        var pattern = allOff()
        pattern[0] = true
        var puzzle = RansomwarePuzzle(pattern: pattern)
        // Nothing drawn yet: every off cell agrees with pattern except cell 0.
        XCTAssertEqual(puzzle.matchingCells, RansomwarePuzzle.cellCount - 1)

        puzzle.toggle(0)
        XCTAssertEqual(puzzle.matchingCells, RansomwarePuzzle.cellCount)
    }

    func testRandomPatternStaysWithinBounds() {
        for _ in 0..<50 {
            let puzzle = RansomwarePuzzle.random()
            let filled = puzzle.pattern.filter { $0 }.count
            XCTAssertGreaterThanOrEqual(filled, RansomwarePuzzle.minFilled)
            XCTAssertLessThanOrEqual(filled, RansomwarePuzzle.maxFilled)
            XCTAssertEqual(puzzle.pattern.count, RansomwarePuzzle.cellCount)
        }
    }

    func testRandomStartsUnsolved() {
        let puzzle = RansomwarePuzzle.random()
        XCTAssertFalse(puzzle.isSolved)
    }
}
