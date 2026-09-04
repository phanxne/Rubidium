//
//  RansomwarePuzzle.swift
//  Rubidium
//
//  The pixel-art grid behind the Ransomware Installation Flow ritual.
//
//  A monochrome pattern is shown once, then hidden. The user has to
//  reproduce it from memory by tapping cells back on. Getting it wrong does
//  not fail the ritual outright - a fresh pattern is dealt and the note
//  reappears, which is the joke: the ransom lied about one payment being
//  the end of it.
//

import Foundation

struct RansomwarePuzzle: Equatable {

    static let gridSize = 5
    static let cellCount = gridSize * gridSize

    /// Bounds on how many cells are lit, so the pattern is never trivial
    /// (all off) or nearly unreadable (nearly solid).
    static let minFilled = 6
    static let maxFilled = cellCount - 4

    let pattern: [Bool]
    private(set) var drawn: [Bool]

    init(pattern: [Bool]) {
        precondition(pattern.count == Self.cellCount, "pattern must cover every cell")
        self.pattern = pattern
        self.drawn = Array(repeating: false, count: Self.cellCount)
    }

    /// A fresh, non-trivial pattern. Not `init()` - a random puzzle has to be
    /// asked for explicitly, so a test can hand in an exact pattern instead
    /// and get deterministic behaviour.
    static func random() -> RansomwarePuzzle {
        var candidate: [Bool]
        repeat {
            candidate = (0..<cellCount).map { _ in Bool.random() }
        } while !(minFilled...maxFilled).contains(candidate.filter { $0 }.count)
        return RansomwarePuzzle(pattern: candidate)
    }

    mutating func toggle(_ index: Int) {
        drawn[index].toggle()
    }

    mutating func reset() {
        drawn = Array(repeating: false, count: Self.cellCount)
    }

    var isSolved: Bool { drawn == pattern }

    /// How close the current redraw is, for a progress hint that does not
    /// give away which cells are wrong.
    var matchingCells: Int {
        zip(drawn, pattern).filter { $0 == $1 }.count
    }
}
