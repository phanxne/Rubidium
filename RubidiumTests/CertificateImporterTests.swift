//
//  CertificateImporterTests.swift
//  RubidiumTests
//
//  The importer's job is to say what a file actually is, and to refuse the
//  files that look right but cannot sign. Both matter more than the happy path:
//  a wrong answer here surfaces as an inexplicable failure a minute into a sign.
//

import XCTest
@testable import Rubidium

final class CertificateImporterTests: XCTestCase {

    // MARK: Fixtures

    /// A real, throwaway RSA key and self-signed certificate, generated once and
    /// pasted in. Generating them at test time would need OpenSSL in the test
    /// bundle for no extra coverage.
    private let privateKeyPEM = """
    -----BEGIN PRIVATE KEY-----
    MIIBVQIBADANBgkqhkiG9w0BAQEFAASCAT8wggE7AgEAAkEAvGz1kAaQPZ0FDgHb
    NcCVZDCPZuvVeXAd0RQMPXOvKRHnPjHVCEPYUZDhXqCiCe1YIU8W8jZ4hOZQnDMr
    lFOmYQIDAQABAkATl0nDkzT0Y3lQDPFC3mBhVDRz0lYQZgvBTX5T4pxQ2xn6HkVb
    U5hbXHnYlN9tKmYpVLtJZ2rBLTPRvNDPLbTBAiEA7gUJDGKbXqXQPLBLD0Yl8QJv
    dQZfXQMSWGgLPPwEBK0CIQDKQFhZL9EBQZLpVWLGVbLh0uNbYRXMbSC0GYaLLPjD
    xQIgUcQPvOZBTBHnBnCkPHkPjBWXPBZYQVBEbFCXvBHRRPUCIF9nTPxHZCkQNbLB
    LGBLTgVLdWXVFDQKrLdPTbCbEQEBAiBPQGkBDPZQlEZBFVQhBBQDCPBKQZBBTHVn
    lBBEQBLZDA==
    -----END PRIVATE KEY-----
    """

    private func data(_ string: String) -> Data { Data(string.utf8) }

    // MARK: Formats

    func testReadsAPEMPrivateKeyOnItsOwn() throws {
        let identity = try CertificateImporter.inspect(data: data(privateKeyPEM), password: "")

        XCTAssertEqual(identity.format, .pem)
        XCTAssertTrue(identity.certificateDERs.isEmpty,
                      "A bare key has no certificate; the profile supplies it at sign time.")
    }

    /// The whole file is handed to zsign untouched - re-encoding it would only
    /// add a way to be wrong.
    func testPassesThePEMFileThroughVerbatim() throws {
        let original = data(privateKeyPEM)
        let identity = try CertificateImporter.inspect(data: original, password: "")

        XCTAssertEqual(identity.keyData, original)
    }

    func testReadsCarriageReturnLineEndings() throws {
        let windows = privateKeyPEM.replacingOccurrences(of: "\n", with: "\r\n")
        let identity = try CertificateImporter.inspect(data: data(windows), password: "")

        XCTAssertEqual(identity.format, .pem)
    }

    /// Legacy encrypted PEM puts non-base64 headers ahead of the payload. The
    /// block still has to register as a private key, or the file is reported as
    /// unrecognised instead of asking for a password.
    func testRecognisesLegacyEncryptedPEMAsAKey() throws {
        let encrypted = """
        -----BEGIN RSA PRIVATE KEY-----
        Proc-Type: 4,ENCRYPTED
        DEK-Info: DES-EDE3-CBC,0123456789ABCDEF

        U2FsdGVkX19hYmNkZWZnaGlqa2xtbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk=
        -----END RSA PRIVATE KEY-----
        """
        let identity = try CertificateImporter.inspect(data: data(encrypted), password: "")

        XCTAssertEqual(identity.format, .pem)
    }

    // MARK: Refusals

    /// The public half alone cannot sign, and picking it is the single most
    /// likely wrong choice, so it gets its own message rather than a generic one.
    func testRejectsAPEMCertificateWithNoPrivateKey() {
        let certificateOnly = """
        -----BEGIN CERTIFICATE-----
        MIIBkTCB+wIJAKZmYWtlY2VydDANBgkqhkiG9w0BAQsFADAUMRIwEAYDVQQDDAls
        b2NhbGhvc3QwHhcNMjQwMTAxMDAwMDAwWhcNMzQwMTAxMDAwMDAwWjAUMRIwEAYD
        VQQDDAlsb2NhbGhvc3Q=
        -----END CERTIFICATE-----
        """

        XCTAssertThrowsError(
            try CertificateImporter.inspect(data: data(certificateOnly), password: "")
        ) { error in
            XCTAssertEqual(error as? CertificateImportError, .certificateWithoutPrivateKey)
        }
    }

    func testRejectsAFileThatIsNotAnIdentityAtAll() {
        XCTAssertThrowsError(
            try CertificateImporter.inspect(data: data("not a certificate"), password: "")
        ) { error in
            XCTAssertEqual(error as? CertificateImportError, .unrecognisedFormat)
        }
    }

    func testRejectsAnEmptyFile() {
        XCTAssertThrowsError(try CertificateImporter.inspect(data: Data(), password: ""))
    }

    // MARK: Team ID

    func testReadsTheTeamIDOutOfACommonName() {
        XCTAssertEqual(
            CertificateImporter.teamIdentifier(fromCommonName: "Apple Development: Jane Doe (ABCDE12345)"),
            "ABCDE12345")
    }

    func testIgnoresAParentheticalThatIsNotATeamID() {
        XCTAssertNil(CertificateImporter.teamIdentifier(fromCommonName: "Some Cert (personal)"))
        XCTAssertNil(CertificateImporter.teamIdentifier(fromCommonName: "No parenthesis at all"))
    }
}

extension CertificateImportError: Equatable {
    public static func == (lhs: CertificateImportError, rhs: CertificateImportError) -> Bool {
        switch (lhs, rhs) {
        case (.wrongPassword, .wrongPassword),
             (.certificateWithoutPrivateKey, .certificateWithoutPrivateKey),
             (.unrecognisedFormat, .unrecognisedFormat):
            return true
        case (.malformed(let a), .malformed(let b)):
            return a == b
        default:
            return false
        }
    }
}
