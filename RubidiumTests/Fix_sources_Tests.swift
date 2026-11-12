import XCTest
@testable import Rubidium

final class Fix_sources_Tests: XCTestCase {

    private struct Probe: Decodable {
        let size: Int64?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            size = container.int64("size")
        }
    }

    func testHugeSizeDoesNotTrap() throws {
        let data = Data(#"{"size": 1e30}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Probe.self, from: data).size)
    }

    func testOrdinarySizeStillDecodes() throws {
        XCTAssertEqual(try JSONDecoder().decode(Probe.self, from: Data(#"{"size": 1234}"#.utf8)).size, 1234)
        XCTAssertEqual(try JSONDecoder().decode(Probe.self, from: Data(#"{"size": 1234.0}"#.utf8)).size, 1234)
        XCTAssertEqual(try JSONDecoder().decode(Probe.self, from: Data(#"{"size": "99"}"#.utf8)).size, 99)
    }

    func testReleaseDateWithoutFractionalSeconds() {
        XCTAssertNotNil(AppCategoryLookup.parseReleaseDate("2024-05-10T07:00:00Z"))
        XCTAssertNotNil(AppCategoryLookup.parseReleaseDate("2024-05-10T07:00:00.123Z"))
    }
}
