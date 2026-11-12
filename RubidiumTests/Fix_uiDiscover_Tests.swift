import XCTest
import SwiftUI
@testable import Rubidium

@MainActor
final class Fix_uiDiscover_Tests: XCTestCase {

    func testCustomAccentSurvivesRelaunch() {
        let suite = "Fix_uiDiscover_Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = ThemeManager(defaults: defaults)
        first.selectCustom(Color(hex: "#12AB34"))
        XCTAssertNil(first.accentPresetID)

        let relaunched = ThemeManager(defaults: defaults)
        XCTAssertNil(relaunched.accentPresetID, "custom selection must persist")
        XCTAssertEqual(relaunched.customAccentHex, first.customAccentHex)
    }

    func testFirstRunDefaultsToRubidiumPreset() {
        let suite = "Fix_uiDiscover_Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(ThemeManager(defaults: defaults).accentPresetID, AccentPreset.rubidium.id)
    }
}
