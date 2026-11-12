import XCTest
@testable import Rubidium

final class Fix_tweaks_Tests: XCTestCase {

    func testDefinitionIDRejectsTraversal() {
        XCTAssertTrue(TweakFetcher.isValidDefinitionID("ellekit"))
        XCTAssertTrue(TweakFetcher.isValidDefinitionID("my-tweak_1.2"))
        XCTAssertFalse(TweakFetcher.isValidDefinitionID("../../Documents/foo"))
        XCTAssertFalse(TweakFetcher.isValidDefinitionID("a/b"))
        XCTAssertFalse(TweakFetcher.isValidDefinitionID(".."))
        XCTAssertFalse(TweakFetcher.isValidDefinitionID(""))
    }

    func testRepoValidation() {
        XCTAssertTrue(TweakFetcher.isValidRepo("owner/name"))
        XCTAssertTrue(TweakFetcher.isValidRepo("some-org/my.repo_1"))
        XCTAssertFalse(TweakFetcher.isValidRepo("owner/my repo"))
        XCTAssertFalse(TweakFetcher.isValidRepo("a/../../b"))
        XCTAssertFalse(TweakFetcher.isValidRepo("owner"))
        XCTAssertFalse(TweakFetcher.isValidRepo(""))
    }
}
