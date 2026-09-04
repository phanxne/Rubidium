//
//  TweakFetcherTests.swift
//  RubidiumTests
//

import XCTest
@testable import Rubidium

final class TweakFetcherTests: XCTestCase {

    private func asset(_ name: String, id: Int = 1) -> TweakFetcher.Asset {
        TweakFetcher.Asset(name: name,
                           downloadURL: URL(string: "https://example.com/\(name)")!,
                           id: id,
                           size: 100)
    }

    func testSelectsFirstMatch() throws {
        let assets = [asset("uYouPlus_19.10.1.dylib", id: 10),
                      asset("uYouPlus_19.09.0.dylib", id: 11)]
        let picked = try TweakFetcher.selectAsset(from: assets,
                                                  pattern: "^uYouPlus.*\\.dylib$")
        XCTAssertEqual(picked.id, 10)
    }

    func testIsCaseInsensitive() throws {
        let assets = [asset("UYOUPLUS.DYLIB")]
        let picked = try TweakFetcher.selectAsset(from: assets, pattern: "uyouplus\\.dylib")
        XCTAssertEqual(picked.name, "UYOUPLUS.DYLIB")
    }

    func testSkipsNonMatchingAssets() throws {
        let assets = [asset("README.md"),
                      asset("source.json"),
                      asset("Tweak.deb", id: 7)]
        let picked = try TweakFetcher.selectAsset(from: assets, pattern: "\\.deb$")
        XCTAssertEqual(picked.id, 7)
    }

    func testNoMatchThrows() {
        let assets = [asset("README.md")]
        XCTAssertThrowsError(try TweakFetcher.selectAsset(from: assets, pattern: "\\.dylib$")) {
            guard case TweakFetchError.noMatchingAsset = $0 else {
                return XCTFail("wrong error: \($0)")
            }
        }
    }

    func testInvalidPatternThrows() {
        let assets = [asset("x.dylib")]
        XCTAssertThrowsError(try TweakFetcher.selectAsset(from: assets, pattern: "[")) {
            guard case TweakFetchError.invalidPattern = $0 else {
                return XCTFail("wrong error: \($0)")
            }
        }
    }

    func testDecodesGitHubRelease() throws {
        let json = """
        {
          "tag_name": "v19.10.1",
          "assets": [
            { "name": "uYouPlus.dylib",
              "browser_download_url": "https://example.com/uYouPlus.dylib",
              "id": 42,
              "size": 1234 }
          ]
        }
        """.data(using: .utf8)!

        struct Release: Decodable { let tagName: String; let assets: [TweakFetcher.Asset]
            enum CodingKeys: String, CodingKey { case tagName = "tag_name"; case assets } }
        let release = try JSONDecoder().decode(Release.self, from: json)
        XCTAssertEqual(release.tagName, "v19.10.1")
        XCTAssertEqual(release.assets.first?.id, 42)
        XCTAssertEqual(release.assets.first?.downloadURL.lastPathComponent, "uYouPlus.dylib")
    }
}
