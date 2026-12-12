import XCTest
@testable import Rubidium

/// Pulling Discover to refresh and then opening a sheet cancels the refresh.
/// That used to raise a "Refresh failed" alert reading "cancelled", as if the
/// repository had done something wrong.
final class RefreshCancellationTests: XCTestCase {

    func testAStoppedRefreshIsNotAFailure() {
        XCTAssertTrue(SourceStore.isCancellation(CancellationError()))
        XCTAssertTrue(SourceStore.isCancellation(URLError(.cancelled)))
    }

    func testARealFailureStillCounts() {
        XCTAssertFalse(SourceStore.isCancellation(URLError(.timedOut)))
        XCTAssertFalse(SourceStore.isCancellation(URLError(.notConnectedToInternet)))
        XCTAssertFalse(SourceStore.isCancellation(SourceFetchError.httpStatus(500)))
    }
}
