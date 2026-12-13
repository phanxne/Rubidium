//
//  LicenceTests.swift
//  RubidiumTests
//
//  The released IPA must carry the licence texts of everything inside it.
//

import XCTest
@testable import Rubidium

final class LicenceTests: XCTestCase {

    /// The repository root, found from this file's path.
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testEveryLicenceIsInTheAppBundle() {
        for licence in BundledLicence.allCases {
            let text = licence.text
            XCTAssertNotNil(text, "\(licence.resourceName).txt is not in the app bundle")
            XCTAssertGreaterThan(text?.count ?? 0, 1_000, "\(licence.resourceName).txt looks truncated")
        }
    }

    func testBundledLicencesMatchTheirSources() throws {
        let sources: [BundledLicence: URL] = [
            .rubidium: root.appendingPathComponent("LICENSE"),
            .zsign: root.appendingPathComponent("Vendor/zsign/LICENSE"),
        ]
        for (licence, source) in sources {
            let expected = try String(contentsOf: source, encoding: .utf8)
            XCTAssertEqual(licence.text, expected,
                           "\(licence.resourceName).txt differs from \(source.lastPathComponent). Copy it again.")
        }
    }

    func testOpenSSLLicenceIsApache2() {
        let text = BundledLicence.openSSL.text ?? ""
        XCTAssertTrue(text.contains("Apache License"))
        XCTAssertTrue(text.contains("Version 2.0, January 2004"))
    }

    func testReflowJoinsWrappedLinesAndKeepsParagraphs() {
        let text = "  The licenses for most software\nare designed  to take away\n\n  a) The work must carry\n     prominent notices.\n"
        XCTAssertEqual(LicenceTextView.reflow(text), [
            "The licenses for most software are designed to take away",
            "a) The work must carry prominent notices.",
        ])
    }
}
