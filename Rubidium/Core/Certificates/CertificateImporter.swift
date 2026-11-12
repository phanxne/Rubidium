//
//  CertificateImporter.swift
//  Rubidium
//
//  Reads a signing identity out of whatever file the user actually has.
//
//  A signing identity is two objects: a private key, and the certificate that
//  vouches for it. Apple issues them as a .p12, but by the time one has been
//  through a provisioning service, a CI secret store or a round trip through
//  `openssl`, it just as often arrives as a PEM bundle, a bare .pem/.key, or a
//  .cer sitting next to its key. Those are the same two objects in different
//  wrappers, and zsign reads every one of them, so Rubidium accepts every one
//  of them too.
//
//  The certificate half is optional. When no certificate file is passed, zsign
//  walks the provisioning profile's DeveloperCertificates and takes whichever
//  one pairs with the private key - so a key plus a .mobileprovision is a
//  complete identity on its own, and the user never has to produce a .p12.
//
//  The private key half is not optional: it is the thing a signature is made
//  with, and no amount of certificate substitutes for it.
//

import Foundation
import Security

// MARK: - Model

/// The wrapper an identity arrived in, which decides how it goes back to zsign.
enum SigningIdentityFormat: String, Sendable {

    /// PKCS#12 - key and certificate in one encrypted container.
    case pkcs12

    /// PEM text holding a private key, usually with its certificate beside it.
    case pem

    /// A bare DER-encoded private key.
    case derKey

    /// Extension for the temporary file the key is written to before signing.
    /// zsign sniffs the contents rather than the name, so this only has to be
    /// honest enough to read in the log.
    var keyFileExtension: String {
        switch self {
        case .pkcs12: return "p12"
        case .pem:    return "pem"
        case .derKey: return "key"
        }
    }
}

/// What came out of the file the user chose.
struct ImportedIdentity: Sendable {

    let format: SigningIdentityFormat

    /// The file verbatim. zsign gets these bytes as `-k`, because every format
    /// here is one it parses itself - re-encoding would only add a way to be
    /// wrong.
    let keyData: Data

    /// Every certificate found alongside the key, DER-encoded, in file order.
    /// Empty when the user supplied a bare key, which is not an error: the
    /// provisioning profile supplies the certificate in that case.
    let certificateDERs: [Data]
}

enum CertificateImportError: LocalizedError {
    case wrongPassword
    case certificateWithoutPrivateKey
    case unrecognisedFormat
    case malformed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .wrongPassword:
            return "Incorrect password for this certificate."
        case .certificateWithoutPrivateKey:
            return "This file holds a certificate but no private key, so it cannot sign "
                 + "anything. Choose the .p12, .pem or .key file that contains the private "
                 + "key - the certificate on its own is only the public half."
        case .unrecognisedFormat:
            return "This file is not a signing identity. Choose a .p12, or a .pem/.key "
                 + "file containing a private key."
        case .malformed(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "The certificate file could not be read\(message.map { ": \($0)" } ?? " (error \(status))")."
        }
    }
}

// MARK: - Importer

enum CertificateImporter {

    /// Classifies `data` and pulls out the key and any certificates in it.
    ///
    /// Nothing is added to the app's Keychain as a `SecIdentity`: zsign takes
    /// the raw file and password, so a Keychain identity would be a second copy
    /// of the same secret with no consumer.
    static func inspect(data: Data, password: String) throws -> ImportedIdentity {

        // PEM is text and self-describing, so it is cheapest to rule in first.
        if let text = asciiText(data), text.contains("-----BEGIN ") {
            return try importPEM(text: text, original: data)
        }

        // PKCS#12 before the bare-certificate check below, so the format most
        // people arrive with is never decided by how another parser feels about
        // its bytes.
        if let identity = try importPKCS12(data: data, password: password) {
            return identity
        }

        // A lone DER certificate parses cleanly and is the single most likely
        // wrong file to pick, so name it rather than calling it unrecognised.
        if SecCertificateCreateWithData(nil, data as CFData) != nil {
            throw CertificateImportError.certificateWithoutPrivateKey
        }

        // Anything else DER-shaped is taken as a private key. zsign's
        // d2i_PrivateKey_bio handles the encodings openssl emits, and it is the
        // only component that can say for certain whether this is one.
        guard data.first == 0x30 else {
            throw CertificateImportError.unrecognisedFormat
        }
        return ImportedIdentity(format: .derKey, keyData: data, certificateDERs: [])
    }

    // MARK: PKCS#12

    /// Returns `nil` when the blob simply is not a p12; throws when it is one
    /// that would not open.
    private static func importPKCS12(data: Data, password: String) throws -> ImportedIdentity? {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]

        var rawItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)

        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw CertificateImportError.wrongPassword
        default:
            // A bare DER key also fails to open as a p12, so a failure alone
            // does not say this is not one. The structure does: if it is a PFX
            // that Security.framework cannot decode (newer PBES2/AES or SHA-256
            // MAC exports, or a damaged file), report that instead of letting
            // it pass as a key whose password was never checked.
            if looksLikePKCS12(data) {
                throw CertificateImportError.malformed(status)
            }
            return nil
        }

        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let identity = first[kSecImportItemIdentity as String] else {
            // A p12 that opened but carries no identity is a certificate-only
            // export - the same mistake as picking a .cer, so say the same thing.
            throw CertificateImportError.certificateWithoutPrivateKey
        }

        // The dictionary value is a SecIdentity; CFTypeRef bridging means it
        // arrives as Any, so go back through Core Foundation to get the cert.
        let secIdentity = identity as! SecIdentity      // swiftlint:disable:this force_cast

        var certificate: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(secIdentity, &certificate)
        guard certStatus == errSecSuccess, let certificate else {
            throw CertificateImportError.malformed(certStatus)
        }

        return ImportedIdentity(format: .pkcs12,
                                keyData: data,
                                certificateDERs: [SecCertificateCopyData(certificate) as Data])
    }

    /// True when `data` starts like a PKCS#12 `PFX`: a SEQUENCE whose first
    /// element is the INTEGER 3 and whose second is a SEQUENCE. Private key
    /// encodings begin with version 0 or 1, so they do not match.
    static func looksLikePKCS12(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 3, bytes[0] == 0x30 else { return false }

        var index = 1
        let lengthByte = bytes[index]
        index += 1
        if lengthByte == 0x80 {
            // BER indefinite length, which some exporters use for PFX.
        } else if lengthByte & 0x80 != 0 {
            index += Int(lengthByte & 0x7F)
        }

        guard bytes.count >= index + 4 else { return false }
        return bytes[index] == 0x02 && bytes[index + 1] == 0x01
            && bytes[index + 2] == 0x03 && bytes[index + 3] == 0x30
    }

    // MARK: PEM

    private static func importPEM(text: String, original: Data) throws -> ImportedIdentity {
        let blocks = pemBlocks(in: text)

        guard blocks.contains(where: \.isPrivateKey) else {
            throw blocks.contains(where: \.isCertificate)
                ? CertificateImportError.certificateWithoutPrivateKey
                : CertificateImportError.unrecognisedFormat
        }

        // The whole file goes to zsign untouched: PEM_read_bio_PrivateKey scans
        // past blocks it does not recognise, so the certificates riding along
        // in the same file are harmless there.
        return ImportedIdentity(format: .pem,
                                keyData: original,
                                certificateDERs: blocks.filter(\.isCertificate).map(\.der))
    }

    private struct PEMBlock {
        let label: String
        let der: Data

        var isCertificate: Bool { label.hasSuffix("CERTIFICATE") && !der.isEmpty }
        var isPrivateKey: Bool  { label.contains("PRIVATE KEY") }
    }

    private static func pemBlocks(in text: String) -> [PEMBlock] {
        var blocks: [PEMBlock] = []
        var openLabel: String?
        var base64 = ""

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("-----BEGIN "), line.hasSuffix("-----") {
                openLabel = String(line.dropFirst(11).dropLast(5))
                base64 = ""
            } else if line.hasPrefix("-----END "), let label = openLabel {
                // A body that will not decode still counts as a block: an
                // encrypted key has to be recognised as a key so it can ask for
                // a password, rather than be reported as an unknown file.
                blocks.append(PEMBlock(label: label, der: Data(base64Encoded: base64) ?? Data()))
                openLabel = nil
                base64 = ""
            } else if openLabel != nil, !line.isEmpty {
                // Legacy encrypted PEM puts "Proc-Type:"/"DEK-Info:" headers
                // ahead of the payload; they are not base64 and would poison it.
                if !line.contains(":") { base64 += line }
            }
        }
        return blocks
    }

    private static func asciiText(_ data: Data) -> String? {
        // PEM is ASCII by definition; isoLatin1 never fails, so it is the safe
        // second try for a file with a stray byte in a comment.
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: Certificate reading

    /// Subject common name of a DER certificate,
    /// e.g. "Apple Development: Jane Doe (ABCDE12345)".
    static func commonName(ofCertificateDER der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return SecCertificateCopySubjectSummary(certificate) as String?
    }

    /// Apple embeds the team ID in the certificate CN's trailing parenthesis:
    /// "Apple Development: Jane Doe (ABCDE12345)". The profile remains the
    /// authoritative source; this is only a fallback for display.
    static func teamIdentifier(fromCommonName name: String) -> String? {
        guard let open = name.lastIndex(of: "("),
              let close = name.lastIndex(of: ")"),
              open < close else { return nil }

        let candidate = String(name[name.index(after: open)..<close])
        let isTeamID = candidate.count == 10
            && candidate.allSatisfy { $0.isUppercase || $0.isNumber }
        return isTeamID ? candidate : nil
    }
}
