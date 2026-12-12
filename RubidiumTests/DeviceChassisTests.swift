import XCTest
import UIKit
@testable import Rubidium

/// The Installed tab's icon follows the phone's front, worked out from the
/// window's safe area. It used to be worked out while the tab bar's body was
/// being computed, and reading the window there broke every navigation push
/// inside a sheet for the rest of the session. The window is now read after
/// the tab bar appears, and the rule itself is a plain function tested here.
///
/// The push bug itself needs a running window and a sheet, which unit tests
/// do not have; it was checked in the simulator.
final class DeviceChassisTests: XCTestCase {

    func testHomeButtonPhonesHaveNoBottomInset() {
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)), .homeButton)
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)), .homeButton)
    }

    func testNotchedPhonesInPortrait() {
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 48, left: 0, bottom: 34, right: 0)), .notch)
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)), .notch)
    }

    func testDynamicIslandPhonesInPortrait() {
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)), .dynamicIsland)
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)), .dynamicIsland)
    }

    /// In landscape the cutout moves to a side and the top inset is zero, which
    /// used to make every Dynamic Island phone launched sideways look notched.
    func testLandscapeReadsTheCutoutFromTheSide() {
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62)), .dynamicIsland)
        XCTAssertEqual(DeviceChassis.classify(UIEdgeInsets(top: 0, left: 48, bottom: 21, right: 48)), .notch)
    }
}
