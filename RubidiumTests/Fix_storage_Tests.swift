import XCTest
@testable import Rubidium

final class Fix_storage_Tests: XCTestCase {

    func testPFXHeaderIsRecognised() {
        let pfx = Data([0x30, 0x82, 0x0A, 0x00, 0x02, 0x01, 0x03, 0x30, 0x82])
        XCTAssertTrue(CertificateImporter.looksLikePKCS12(pfx))
    }

    func testPKCS8KeyIsNotPKCS12() {
        let key = Data([0x30, 0x82, 0x04, 0xBD, 0x02, 0x01, 0x00, 0x30, 0x0D])
        XCTAssertFalse(CertificateImporter.looksLikePKCS12(key))
    }

    func testSaveViewContextReportsSuccess() {
        let stack = CoreDataStack.makeInMemory()
        XCTAssertTrue(stack.saveViewContext())
    }
}
