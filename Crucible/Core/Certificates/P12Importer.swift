//
//  P12Importer.swift
//  Crucible
//
//  Validates a .p12 and pulls the display name out of it.
//
//  SecPKCS12Import is the only way to confirm a password is correct without
//  reimplementing PKCS#12, and it doubles as the source of the certificate's
//  common name so the user does not have to type one.
//

import Foundation
import Security

struct P12Contents: Sendable {
    /// Certificate common name, e.g. "Apple Development: Jane Doe (ABCDE12345)".
    let commonName: String
    /// Team ID parsed out of the common name's trailing parenthesis, when present.
    let teamIdentifierHint: String?
    let hasPrivateKey: Bool
    /// DER encoding of the leaf certificate, compared against the profile's
    /// DeveloperCertificates to catch a mismatched cert/profile pair at import
    /// time rather than at sign time.
    let certificateData: Data
}

enum P12ImportError: LocalizedError {
    case wrongPassword
    case malformed(OSStatus)
    case noIdentityFound

    var errorDescription: String? {
        switch self {
        case .wrongPassword:
            return "Incorrect password for this certificate."
        case .malformed(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "The .p12 file could not be read\(message.map { ": \($0)" } ?? " (error \(status))")."
        case .noIdentityFound:
            return "The .p12 file contains no signing identity. It may be a certificate without its private key."
        }
    }
}

enum P12Importer {

    /// Decrypts the p12 to verify the password and read its certificate.
    ///
    /// The imported identity is deliberately *not* added to the app's Keychain
    /// as a SecIdentity: zsign takes the raw p12 file and password on the
    /// command line, so a Keychain identity would be a second copy of the same
    /// secret with no consumer.
    static func inspect(data: Data, password: String) throws -> P12Contents {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]

        var rawItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)

        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw P12ImportError.wrongPassword
        default:
            throw P12ImportError.malformed(status)
        }

        guard let items = rawItems as? [[String: Any]], let first = items.first else {
            throw P12ImportError.noIdentityFound
        }

        guard let identity = first[kSecImportItemIdentity as String] else {
            throw P12ImportError.noIdentityFound
        }

        // The dictionary value is a SecIdentity; CFTypeRef bridging means it
        // arrives as Any, so go back through Core Foundation to get the cert.
        let secIdentity = identity as! SecIdentity      // swiftlint:disable:this force_cast

        var certificate: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(secIdentity, &certificate)
        guard certStatus == errSecSuccess, let certificate else {
            throw P12ImportError.malformed(certStatus)
        }

        let summary = SecCertificateCopySubjectSummary(certificate) as String?
        let commonName = summary ?? "Unnamed Certificate"

        return P12Contents(commonName: commonName,
                           teamIdentifierHint: teamIdentifier(fromCommonName: commonName),
                           hasPrivateKey: true,
                           certificateData: SecCertificateCopyData(certificate) as Data)
    }

    /// Apple embeds the team ID in the certificate CN's trailing parenthesis:
    /// "Apple Development: Jane Doe (ABCDE12345)". The profile remains the
    /// authoritative source; this is only a fallback for display.
    private static func teamIdentifier(fromCommonName name: String) -> String? {
        guard let open = name.lastIndex(of: "("),
              let close = name.lastIndex(of: ")"),
              open < close else { return nil }

        let candidate = String(name[name.index(after: open)..<close])
        let isTeamID = candidate.count == 10
            && candidate.allSatisfy { $0.isUppercase || $0.isNumber }
        return isTeamID ? candidate : nil
    }
}
