//
//  TLSIdentityStore.swift
//  Crucible
//
//  The TLS certificate the local install server presents.
//
//  This is NOT the signing certificate. It exists for one reason: itms-services
//  is handled by iOS's own installer process, which requires HTTPS and trusts
//  only the system root store. An app cannot add roots to that store
//  (SecTrustSettingsSetTrustSettings is macOS-only) and the installer ignores
//  user-installed configuration profiles, so a self-signed certificate cannot
//  work no matter how it is presented.
//
//  The workable arrangement is a genuinely CA-signed certificate for a real
//  domain whose public DNS A record points at 127.0.0.1. The user owns the
//  domain and supplies the certificate here.
//

import Foundation
import Network
import Security

// MARK: - Model

struct TLSIdentity {
    /// Identity plus any intermediates, so the chain the installer sees is complete.
    let secIdentity: SecIdentity
    let certificateChain: [SecCertificate]
    let commonName: String

    /// sec_identity_t for NWProtocolTLS.
    ///
    /// Built with the full chain: a leaf alone often validates on a Mac (which
    /// caches intermediates) and then fails on a clean device.
    func makeSecurityIdentity() -> sec_identity_t? {
        if certificateChain.isEmpty {
            return sec_identity_create(secIdentity)
        }
        return sec_identity_create_with_certificates(secIdentity,
                                                     certificateChain as CFArray)
    }
}

enum TLSIdentityError: LocalizedError {
    case notConfigured
    case wrongPassword
    case malformed(OSStatus)
    case noIdentityFound
    case hostnameMissing

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "No TLS certificate has been imported. Set one up in Settings › Installation."
        case .wrongPassword:
            return "Incorrect password for the TLS certificate bundle."
        case .malformed(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "The TLS bundle could not be read\(message.map { ": \($0)" } ?? " (error \(status))")."
        case .noIdentityFound:
            return "The bundle contains no identity. Export it with both the certificate and its private key."
        case .hostnameMissing:
            return "No hostname is configured. Set the domain your certificate was issued for."
        }
    }
}

// MARK: - Store

@MainActor
final class TLSIdentityStore: ObservableObject {

    private enum Key {
        static let hostname = "install.tls.hostname"
        static let commonName = "install.tls.commonName"
        static let importedAt = "install.tls.importedAt"
    }

    private static let keychainAccount = "app.crucible.tls.server"
    private static let p12Service = "app.crucible.tls.p12"
    private static let passwordService = "app.crucible.tls.password"

    /// The domain the certificate was issued for. Its public DNS A record must
    /// resolve to 127.0.0.1.
    @Published var hostname: String {
        didSet { defaults.set(hostname, forKey: Key.hostname) }
    }

    @Published private(set) var commonName: String?
    @Published private(set) var importedAt: Date?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.hostname = defaults.string(forKey: Key.hostname) ?? ""
        self.commonName = defaults.string(forKey: Key.commonName)
        self.importedAt = defaults.object(forKey: Key.importedAt) as? Date
    }

    var isConfigured: Bool {
        commonName != nil && !hostname.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var trimmedHostname: String {
        hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: Importing

    /// Validates a PKCS#12 bundle and stores it.
    ///
    /// PKCS#12 rather than a PEM pair because iOS can turn a p12 straight into a
    /// SecIdentity; assembling one from separate PEM files means importing the
    /// key and certificate into the Keychain and querying them back, for no
    /// gain. `openssl pkcs12 -export` produces one in a single command.
    @discardableResult
    func importBundle(from url: URL, password: String) throws -> String {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let identity = try Self.parse(data: data, password: password)

        try KeychainStore.storeRaw(data: data,
                                   service: Self.p12Service,
                                   account: Self.keychainAccount)
        try KeychainStore.storeRaw(data: Data(password.utf8),
                                   service: Self.passwordService,
                                   account: Self.keychainAccount)

        commonName = identity.commonName
        importedAt = Date()
        defaults.set(identity.commonName, forKey: Key.commonName)
        defaults.set(importedAt, forKey: Key.importedAt)

        // Pre-fill the hostname from the certificate when the user has not set
        // one; a wildcard leaf still needs a concrete subdomain, so only take
        // names that are already concrete.
        if trimmedHostname.isEmpty, !identity.commonName.hasPrefix("*") {
            hostname = identity.commonName
        }

        return identity.commonName
    }

    func removeBundle() {
        KeychainStore.deleteRaw(service: Self.p12Service, account: Self.keychainAccount)
        KeychainStore.deleteRaw(service: Self.passwordService, account: Self.keychainAccount)
        commonName = nil
        importedAt = nil
        defaults.removeObject(forKey: Key.commonName)
        defaults.removeObject(forKey: Key.importedAt)
    }

    // MARK: Loading

    /// Rebuilds the identity from the Keychain for a server start.
    func loadIdentity() throws -> TLSIdentity {
        guard commonName != nil else { throw TLSIdentityError.notConfigured }

        let data = try KeychainStore.readRaw(service: Self.p12Service,
                                             account: Self.keychainAccount)
        let passwordData = try KeychainStore.readRaw(service: Self.passwordService,
                                                     account: Self.keychainAccount)
        let password = String(data: passwordData, encoding: .utf8) ?? ""

        return try Self.parse(data: data, password: password)
    }

    // MARK: Parsing

    private static func parse(data: Data, password: String) throws -> TLSIdentity {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]

        var rawItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)

        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw TLSIdentityError.wrongPassword
        default:
            throw TLSIdentityError.malformed(status)
        }

        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            throw TLSIdentityError.noIdentityFound
        }

        let identity = rawIdentity as! SecIdentity      // swiftlint:disable:this force_cast

        var certificate: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(identity, &certificate)
        guard certStatus == errSecSuccess, let certificate else {
            throw TLSIdentityError.malformed(certStatus)
        }

        // kSecImportItemCertChain includes the leaf plus any intermediates that
        // were exported with it.
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? [certificate]

        let name = (SecCertificateCopySubjectSummary(certificate) as String?) ?? "TLS Certificate"

        return TLSIdentity(secIdentity: identity,
                           certificateChain: chain,
                           commonName: name)
    }
}
