import XCTest
import SwiftUI
@testable import Rubidium

/// At the accessibility text sizes identifiers wrapped like words and came
/// out hyphenated: `com.example.app` read as `com.exam-` / `ple.ap-` / `p`.
/// They now break only after a dot.
final class IdentifierWrappingTests: XCTestCase {

    private let joiner: Character = "\u{2060}"
    private let breakHere: Character = "\u{200B}"

    func testTheOnlyBreaksAreAfterDots() {
        let shown = Text.wrappingAtDots("com.example.app")
        XCTAssertEqual(shown.split(separator: breakHere).map { String($0.filter { $0 != joiner }) },
                       ["com.", "example.", "app"])
    }

    func testEveryPartIsHeldTogether() {
        let shown = Text.wrappingAtDots("ab.cd")
        XCTAssertEqual(shown, "a\u{2060}b\u{2060}.\u{200B}c\u{2060}d")
    }

    func testTheVisibleTextIsUnchanged() {
        let identifier = "TEAMID.com.example.app"
        let shown = Text.wrappingAtDots(identifier)
        XCTAssertEqual(String(shown.filter { $0 != joiner && $0 != breakHere }), identifier)
    }

    func testAnIdentifierWithoutDotsIsOnlyJoined() {
        XCTAssertFalse(Text.wrappingAtDots("hostname").contains(breakHere))
        XCTAssertEqual(Text.wrappingAtDots(""), "")
    }
}
