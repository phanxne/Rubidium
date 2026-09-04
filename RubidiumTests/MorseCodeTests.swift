//
//  MorseCodeTests.swift
//  RubidiumTests
//

import XCTest
@testable import Rubidium

final class MorseCodeTests: XCTestCase {

    func testAlphabetIsComplete() {
        for character in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            XCTAssertNotNil(MorseCode.pattern(for: character), "no code for \(character)")
        }
    }

    func testEveryCodeIsUnique() {
        // Two letters sharing a pattern would make the ritual unpassable for
        // one of them, since the check is by exact string.
        let codes = Set(MorseCode.table.values)
        XCTAssertEqual(codes.count, MorseCode.table.count)
    }

    func testCodesUseOnlyDotsAndDashes() {
        for code in MorseCode.table.values {
            XCTAssertTrue(code.allSatisfy { $0 == "." || $0 == "-" }, code)
        }
    }

    func testLowercaseIsAccepted() {
        XCTAssertEqual(MorseCode.pattern(for: "s"), "...")
        XCTAssertEqual(MorseCode.pattern(for: "S"), "...")
    }

    func testTargetDropsExtensionAndPunctuation() {
        XCTAssertEqual(MorseCode.target(fromFilename: "De-lta_4.2.1.ipa"), "DELTA")
    }

    func testTargetIsCappedAtRequiredLength() {
        let target = MorseCode.target(fromFilename: "AVeryLongApplicationName.ipa")
        XCTAssertEqual(target.count, MorseCode.requiredCharacters)
    }

    func testTargetIsAlwaysTappable() {
        // Every character handed to the ritual must have a code, or the
        // expected pattern comes out empty and the character can never match.
        for name in ["___.ipa", "!!!.ipa", "", "café.ipa", "🙂.ipa"] {
            let target = MorseCode.target(fromFilename: name)
            XCTAssertFalse(target.isEmpty, "empty target for \(name)")
            for character in target {
                XCTAssertNotNil(MorseCode.pattern(for: character), "\(character) in \(name)")
            }
        }
    }

    func testTargetIsStable() {
        XCTAssertEqual(MorseCode.target(fromFilename: "Delta.ipa"),
                       MorseCode.target(fromFilename: "Delta.ipa"))
    }
}

final class MorseKeyerTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// Taps one character's worth of symbols and lets the pause run out.
    @discardableResult
    private func tap(_ pattern: String,
                     into keyer: inout MorseKeyer,
                     from origin: Date) -> MorseKeyer.Verdict? {
        var now = origin
        for symbol in pattern {
            keyer.press(at: now)
            // Comfortably either side of the threshold, so the test is about
            // the rule and not about the exact boundary.
            now = now.addingTimeInterval(symbol == "-" ? 0.4 : 0.05)
            keyer.release(at: now)
            now = now.addingTimeInterval(0.1)
        }
        return keyer.commitIfIdle(at: now.addingTimeInterval(MorseKeyer.commitSeconds))
    }

    func testShortPressIsADotAndLongPressIsADash() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        keyer.press(at: start)
        XCTAssertEqual(keyer.release(at: start.addingTimeInterval(0.05)), .dot)
        keyer.press(at: start.addingTimeInterval(1))
        XCTAssertEqual(keyer.release(at: start.addingTimeInterval(1.5)), .dash)
    }

    func testNothingCommitsBeforeThePauseHasRun() {
        var keyer = MorseKeyer(subject: "Sample.ipa")   // S = ...
        keyer.press(at: start)
        keyer.release(at: start.addingTimeInterval(0.05))
        XCTAssertNil(keyer.commitIfIdle(at: start.addingTimeInterval(0.5)))
        XCTAssertEqual(keyer.index, 0)
    }

    func testNothingCommitsWhileTheKeyIsStillHeld() {
        // A long dash must not be cut in half by the commit timer.
        var keyer = MorseKeyer(subject: "Sample.ipa")
        keyer.press(at: start)
        keyer.release(at: start.addingTimeInterval(0.05))
        keyer.press(at: start.addingTimeInterval(0.1))
        XCTAssertNil(keyer.commitIfIdle(at: start.addingTimeInterval(5)))
    }

    func testCorrectCharacterAdvances() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        XCTAssertEqual(tap("...", into: &keyer, from: start), .correct(finished: false))
        XCTAssertEqual(keyer.index, 1)
        XCTAssertEqual(keyer.mistakes, 0)
    }

    func testWrongCharacterCostsOnlyThatCharacter() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        XCTAssertEqual(tap("...", into: &keyer, from: start), .correct(finished: false))
        XCTAssertEqual(tap("...", into: &keyer, from: start.addingTimeInterval(10)), .wrong)
        XCTAssertEqual(keyer.index, 1, "progress already made must survive a mistake")
        XCTAssertEqual(keyer.mistakes, 1)
        XCTAssertTrue(keyer.isWrong)
        XCTAssertTrue(keyer.typed.isEmpty, "the failed attempt must be cleared")
    }

    func testTappingTheWholeTargetFinishes() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        var now = start
        var last: MorseKeyer.Verdict?
        for character in keyer.characters {
            let pattern = MorseCode.pattern(for: character)!
            last = tap(pattern, into: &keyer, from: now)
            now = now.addingTimeInterval(10)
        }
        XCTAssertEqual(last, .correct(finished: true))
        XCTAssertTrue(keyer.isComplete)
        XCTAssertEqual(keyer.mistakes, 0)
    }

    func testCompletedKeyerStopsAcceptingInput() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        var now = start
        for character in keyer.characters {
            tap(MorseCode.pattern(for: character)!, into: &keyer, from: now)
            now = now.addingTimeInterval(10)
        }
        keyer.press(at: now)
        XCTAssertNil(keyer.release(at: now.addingTimeInterval(0.05)))
        XCTAssertNil(keyer.commitIfIdle(at: now.addingTimeInterval(5)))
    }

    func testReleaseWithoutPressIsIgnored() {
        var keyer = MorseKeyer(subject: "Sample.ipa")
        XCTAssertNil(keyer.release(at: start))
        XCTAssertTrue(keyer.typed.isEmpty)
    }
}
