import XCTest
import UIKit
@testable import Rubidium

/// A symbol newer than the running iOS draws nothing. On iOS 17 the Discover
/// tab had no icon and the empty Discover screen had no picture, because
/// `text.rectangle.page` arrived in iOS 18.
///
/// Run on the oldest simulator runtime to catch these. iOS 15 and 16 runtimes
/// are not installed here, so `standIns` was checked against the SF Symbols
/// availability list: every stand-in exists on iOS 15.
final class CompatibleSymbolTests: XCTestCase {

    func testEveryStandInDrawsOnThisIOS() {
        for (symbol, standIn) in CompatibleSymbol.standIns {
            XCTAssertNotNil(UIImage(systemName: standIn), "\(symbol) falls back to \(standIn), which this iOS lacks")
            XCTAssertNotNil(UIImage(systemName: CompatibleSymbol.name(symbol)), symbol)
        }
    }

    func testASymbolThisIOSHasIsLeftAlone() {
        XCTAssertEqual(CompatibleSymbol.name("star.fill"), "star.fill")
        XCTAssertEqual(CompatibleSymbol.name("not.a.symbol"), "not.a.symbol")
    }

    func testTheInstalledTabAlwaysHasAnIcon() {
        for chassis in [DeviceChassis.homeButton, .notch, .dynamicIsland] {
            XCTAssertNotNil(UIImage(systemName: chassis.symbolName), "\(chassis)")
        }
    }

    func testEveryCategoryTileHasAGlyph() {
        for category in CategoryStyle.defaultOrder + ["Unknown Category"] {
            for part in CategoryStyle.style(for: category).parts {
                XCTAssertNotNil(UIImage(systemName: part.symbol), "\(category): \(part.symbol)")
            }
        }
    }

    /// Every symbol written straight into a `systemName:`, `systemImage:` or
    /// `icon:` argument has to exist on this iOS. A newer one must go through
    /// `CompatibleSymbol.name`, which this pattern does not match.
    func testNoSourceUsesASymbolThisIOSLacks() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Rubidium")
        let pattern = try NSRegularExpression(pattern: #"(?:systemName|systemImage|icon): "([a-z0-9.]+)""#)
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty, "no sources found at \(sources.path)")

        var missing: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let symbol = String(text[range])
                if UIImage(systemName: symbol) == nil {
                    missing.append("\(file.lastPathComponent): \(symbol)")
                }
            }
        }
        XCTAssertEqual(missing, [], "use CompatibleSymbol.name for these")
    }
}
