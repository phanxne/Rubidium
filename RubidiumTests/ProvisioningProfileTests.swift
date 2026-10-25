//
//  ProvisioningProfileTests.swift
//  RubidiumTests
//
//  The profile parser reads a plist out of a CMS envelope by locating the
//  document bounds, so the edge cases worth pinning down are all about where
//  those bounds are found.
//

import XCTest
@testable import Rubidium

final class ProvisioningProfileTests: XCTestCase {

    /// Wraps a plist in bytes that stand in for the CMS signature envelope.
    private func makeProfile(_ dictionary: [String: Any],
                             prologue: String = "\u{0}\u{1}CMS-ish binary prologue \u{2}",
                             epilogue: String = "trailing signature bytes") throws -> Data {
        let plist = try PropertyListSerialization.data(fromPropertyList: dictionary,
                                                       format: .xml,
                                                       options: 0)
        var data = Data(prologue.utf8)
        data.append(plist)
        data.append(Data(epilogue.utf8))
        return data
    }

    private var validPlist: [String: Any] {
        [
            "Name": "Rubidium Development",
            "UUID": "1234ABCD-0000-0000-0000-00000000BEEF",
            "TeamIdentifier": ["ABCDE12345"],
            "TeamName": "Test Team",
            "AppIDName": "Rubidium",
            "ExpirationDate": Date().addingTimeInterval(60 * 60 * 24 * 365),
            "ProvisionedDevices": ["device-a", "device-b"],
            "Platform": ["iOS"],
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "com.apple.developer.team-identifier": "ABCDE12345",
                "aps-environment": "development"
            ]
        ]
    }

    func testParsesFieldsFromCMSWrappedProfile() throws {
        let profile = try ProvisioningProfile.parse(data: try makeProfile(validPlist))

        XCTAssertEqual(profile.name, "Rubidium Development")
        XCTAssertEqual(profile.teamIdentifier, "ABCDE12345")
        XCTAssertEqual(profile.applicationIdentifier, "ABCDE12345.com.example.app")
        XCTAssertEqual(profile.provisionedDevices?.count, 2)
        XCTAssertFalse(profile.isExpired)
    }

    /// The prefix must be stripped so the pattern can be compared against a
    /// bundle ID - this drives both the sign-time warning and the prefill.
    func testBundleIdentifierPatternStripsTeamPrefix() throws {
        let profile = try ProvisioningProfile.parse(data: try makeProfile(validPlist))
        XCTAssertEqual(profile.bundleIdentifierPattern, "com.example.app")
        XCTAssertFalse(profile.isWildcard)
        XCTAssertTrue(profile.matches(bundleIdentifier: "com.example.app"))
        XCTAssertFalse(profile.matches(bundleIdentifier: "com.example.other"))
    }

    func testWildcardProfileMatchesAnything() throws {
        var plist = validPlist
        plist["Entitlements"] = ["application-identifier": "ABCDE12345.*"]

        let profile = try ProvisioningProfile.parse(data: try makeProfile(plist))
        XCTAssertTrue(profile.isWildcard)
        XCTAssertTrue(profile.matches(bundleIdentifier: "anything.at.all"))
    }

    func testPrefixWildcardMatchesOnlyItsRange() throws {
        var plist = validPlist
        plist["Entitlements"] = ["application-identifier": "ABCDE12345.com.example.*"]

        let profile = try ProvisioningProfile.parse(data: try makeProfile(plist))
        XCTAssertTrue(profile.matches(bundleIdentifier: "com.example.thing"))
        XCTAssertFalse(profile.matches(bundleIdentifier: "com.other.thing"))
    }

    /// A "</plist>" appearing in the envelope before the payload must not
    /// truncate the extracted range.
    func testIgnoresClosingTagInPrologue() throws {
        let data = try makeProfile(validPlist,
                                   prologue: "junk </plist> more junk ")
        let profile = try ProvisioningProfile.parse(data: data)
        XCTAssertEqual(profile.name, "Rubidium Development")
    }

    func testExpiredProfileIsReportedExpired() throws {
        var plist = validPlist
        plist["ExpirationDate"] = Date().addingTimeInterval(-86_400 * 2)

        let profile = try ProvisioningProfile.parse(data: try makeProfile(plist))
        XCTAssertTrue(profile.isExpired)
        XCTAssertLessThan(profile.daysUntilExpiry ?? 0, 0)
    }

    func testRejectsDataWithNoEmbeddedPlist() {
        let data = Data("this is not a provisioning profile".utf8)
        XCTAssertThrowsError(try ProvisioningProfile.parse(data: data))
    }

    func testEntitlementNoiseIsFilteredFromDisplay() throws {
        let profile = try ProvisioningProfile.parse(data: try makeProfile(validPlist))
        XCTAssertEqual(profile.interestingEntitlementKeys, ["aps-environment"])
    }
}
