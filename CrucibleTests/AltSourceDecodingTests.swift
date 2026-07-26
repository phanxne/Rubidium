//
//  AltSourceDecodingTests.swift
//  CrucibleTests
//
//  Pins the decoder against the shapes live repositories actually use, not just
//  the documented one. Each case here corresponds to something observed in a
//  real source.
//

import XCTest
@testable import Crucible

final class AltSourceDecodingTests: XCTestCase {

    private func decode(_ json: String) throws -> AltSource {
        try JSONDecoder().decode(AltSource.self, from: Data(json.utf8))
    }

    // MARK: - Modern format

    func testDecodesModernVersionsArray() throws {
        let source = try decode("""
        {
          "name": "Modern Repo",
          "identifier": "com.example.repo",
          "apps": [{
            "name": "Demo",
            "bundleIdentifier": "com.example.demo",
            "developerName": "Dev",
            "iconURL": "https://example.com/icon.png",
            "localizedDescription": "A demo.",
            "versions": [
              { "version": "2.0", "buildVersion": "20", "date": "2026-01-05T10:00:00Z",
                "downloadURL": "https://example.com/v2.ipa", "size": 2000 },
              { "version": "1.0", "buildVersion": "10", "date": "2025-01-05T10:00:00Z",
                "downloadURL": "https://example.com/v1.ipa", "size": 1000 }
            ]
          }]
        }
        """)

        XCTAssertEqual(source.name, "Modern Repo")
        XCTAssertEqual(source.apps.count, 1)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.versions.count, 2)
        XCTAssertEqual(app.versions.first?.version, "2.0")
        XCTAssertEqual(app.versions.first?.size, 2000)
    }

    /// AltStore's documented rule: the FIRST entry is latest, regardless of date.
    /// Sorting by date is a common third-party bug.
    func testLatestVersionIsFirstEntryNotNewestDate() throws {
        let source = try decode("""
        {
          "name": "Out Of Order",
          "apps": [{
            "name": "Demo", "bundleIdentifier": "com.example.demo",
            "versions": [
              { "version": "3.0", "date": "2020-01-01T00:00:00Z",
                "downloadURL": "https://example.com/three.ipa", "size": 1 },
              { "version": "9.9", "date": "2026-01-01T00:00:00Z",
                "downloadURL": "https://example.com/nine.ipa", "size": 1 }
            ]
          }]
        }
        """)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.latestVersion?.version, "3.0",
                       "Latest must be the first listed entry, not the newest date.")
    }

    // MARK: - Legacy format

    func testDecodesLegacyFlatFields() throws {
        let source = try decode("""
        {
          "name": "Legacy Repo",
          "apps": [{
            "name": "Old App",
            "bundleIdentifier": "com.example.old",
            "developerName": "Someone",
            "version": "1.4",
            "versionDate": "2023-02-17",
            "versionDescription": "Bug fixes.",
            "downloadURL": "https://example.com/old.ipa",
            "size": 12345678,
            "screenshotURLs": ["https://example.com/a.png", "https://example.com/b.png"]
          }]
        }
        """)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.versions.count, 1, "Flat fields must synthesize a single version.")

        let version = try XCTUnwrap(app.versions.first)
        XCTAssertEqual(version.version, "1.4")
        XCTAssertEqual(version.size, 12_345_678)
        XCTAssertEqual(version.localizedDescription, "Bug fixes.")
        XCTAssertNotNil(version.date, "Date-only format must parse.")
        XCTAssertEqual(app.screenshots.iphone.count, 2)
    }

    /// Observed in the wild: an app carries both flat fields and a versions
    /// array describing the same release. The array must win.
    func testVersionsArrayWinsOverDuplicateFlatFields() throws {
        let source = try decode("""
        {
          "name": "Both",
          "apps": [{
            "name": "Demo", "bundleIdentifier": "com.example.demo",
            "version": "3.4.2",
            "downloadURL": "https://example.com/flat.ipa",
            "size": 100,
            "versions": [
              { "version": "3.4.2", "buildVersion": "293",
                "downloadURL": "https://example.com/array.ipa", "size": 90365958 }
            ]
          }]
        }
        """)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.versions.count, 1)
        XCTAssertEqual(app.versions.first?.downloadURL.absoluteString,
                       "https://example.com/array.ipa")
        XCTAssertEqual(app.versions.first?.size, 90_365_958)
    }

    // MARK: - Screenshots

    func testDecodesScreenshotShorthandArray() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "screenshots": ["https://example.com/1.png", "https://example.com/2.png"],
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.screenshots.iphone.count, 2)
        XCTAssertNil(app.screenshots.iphone.first?.width)
    }

    func testDecodesScreenshotObjectsWithDimensions() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "screenshots": [
              { "imageURL": "https://example.com/1.png", "width": 2556, "height": 1179 }
            ],
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        let shot = try XCTUnwrap(source.apps.first?.screenshots.iphone.first)
        XCTAssertEqual(shot.width, 2556)
        XCTAssertEqual(shot.height, 1179)
        XCTAssertEqual(shot.aspectRatio ?? 0, 2556.0 / 1179.0, accuracy: 0.0001)
    }

    func testDecodesDeviceSpecificScreenshots() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "screenshots": {
              "iphone": ["https://example.com/p1.png"],
              "ipad": [{ "imageURL": "https://example.com/t1.png", "width": 1668, "height": 2388 }]
            },
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        let screenshots = try XCTUnwrap(source.apps.first?.screenshots)
        XCTAssertEqual(screenshots.iphone.count, 1)
        XCTAssertEqual(screenshots.ipad.count, 1)
        XCTAssertEqual(screenshots.ipad.first?.width, 1668)
    }

    // MARK: - Permissions

    /// Some sources emit `"privacy": []` rather than a dictionary. Decoding must
    /// survive it instead of dropping the whole app.
    func testPrivacyAsEmptyArrayDoesNotFailTheApp() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "appPermissions": { "entitlements": [], "privacy": [] },
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        XCTAssertEqual(source.apps.count, 1)
        XCTAssertTrue(source.apps[0].permissions.isEmpty)
    }

    func testPrivacyAsDictionaryDecodes() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "appPermissions": {
              "entitlements": ["com.apple.developer.siri"],
              "privacy": { "NSCameraUsageDescription": "To take photos." }
            },
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        let permissions = try XCTUnwrap(source.apps.first?.permissions)
        XCTAssertEqual(permissions.entitlements, ["com.apple.developer.siri"])
        XCTAssertEqual(permissions.privacy["NSCameraUsageDescription"], "To take photos.")
    }

    // MARK: - Robustness

    /// A repository with no `identifier` is common; the URL is the real identity.
    func testSourceWithoutIdentifierStillDecodes() throws {
        let source = try decode("""
        { "name": "No ID", "apps": [
          { "name": "A", "bundleIdentifier": "com.a",
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}] }
        ] }
        """)

        XCTAssertNil(source.identifier)
        XCTAssertEqual(source.apps.count, 1)
    }

    /// One malformed app must not discard the rest of the repository.
    func testMalformedAppIsSkippedNotFatal() throws {
        let source = try decode("""
        {
          "name": "Mixed",
          "apps": [
            { "name": "Broken - no bundle id",
              "versions": [{"version":"1","downloadURL":"https://example.com/b.ipa","size":1}] },
            { "name": "Good", "bundleIdentifier": "com.good",
              "versions": [{"version":"1","downloadURL":"https://example.com/g.ipa","size":1}] }
          ]
        }
        """)

        XCTAssertEqual(source.apps.count, 1)
        XCTAssertEqual(source.apps.first?.bundleIdentifier, "com.good")
    }

    /// A version with no downloadURL cannot be installed, so it is dropped
    /// rather than shown with a dead button.
    func testVersionWithoutDownloadURLIsDropped() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "versions": [
              { "version": "2.0" },
              { "version": "1.0", "downloadURL": "https://example.com/a.ipa", "size": 5 }
            ]
          }]
        }
        """)

        let app = try XCTUnwrap(source.apps.first)
        XCTAssertEqual(app.versions.count, 1)
        XCTAssertEqual(app.versions.first?.version, "1.0")
    }

    func testSizeAsStringDecodes() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "bundleIdentifier": "com.a",
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":"4096"}]
          }]
        }
        """)

        XCTAssertEqual(source.apps.first?.versions.first?.size, 4096)
    }

    func testAppIDIsAcceptedAsBundleIdentifierAlias() throws {
        let source = try decode("""
        {
          "name": "R", "apps": [{
            "name": "A", "appID": "com.aliased",
            "versions": [{"version":"1","downloadURL":"https://example.com/a.ipa","size":1}]
          }]
        }
        """)

        XCTAssertEqual(source.apps.first?.bundleIdentifier, "com.aliased")
    }

    // MARK: - Dates

    func testParsesAllObservedDateFormats() {
        XCTAssertNotNil(AltDateParser.parse("2023-02-17"))
        XCTAssertNotNil(AltDateParser.parse("2023-02-17T12:00:00-06:00"))
        XCTAssertNotNil(AltDateParser.parse("2024-03-01T03:47:43Z"))
        XCTAssertNotNil(AltDateParser.parse("2024-03-01T03:47:43.512Z"))
        XCTAssertNil(AltDateParser.parse("not a date"))
    }

    // MARK: - URL normalisation

    func testNormalizesUserEnteredURLs() {
        XCTAssertEqual(SourceFetcher.normalize("example.com/apps.json")?.absoluteString,
                       "https://example.com/apps.json")
        XCTAssertEqual(SourceFetcher.normalize("https://example.com/apps.json")?.absoluteString,
                       "https://example.com/apps.json")
        XCTAssertEqual(
            SourceFetcher.normalize("altstore://source?url=https%3A%2F%2Fexample.com%2Fapps.json")?
                .absoluteString,
            "https://example.com/apps.json")
        XCTAssertNil(SourceFetcher.normalize("   "))
    }

    // MARK: - Compatibility

    func testOSVersionComparison() {
        let current = ProcessInfo.processInfo.operatingSystemVersion

        XCTAssertTrue(OSVersion.currentSatisfies(minimum: "1.0", maximum: nil))
        XCTAssertFalse(OSVersion.currentSatisfies(minimum: "99.0", maximum: nil))
        XCTAssertFalse(OSVersion.currentSatisfies(minimum: nil, maximum: "1.0"))
        XCTAssertTrue(OSVersion.currentSatisfies(minimum: nil, maximum: nil))

        // maxOSVersion is inclusive of the running major version.
        XCTAssertTrue(OSVersion.currentSatisfies(minimum: nil,
                                                 maximum: "\(current.majorVersion).99"))
    }
}
