//
//  TLSIdentityStore.swift
//  Rubidium
//
//  The TLS certificate the local install server presents.
//
//  This is NOT the signing certificate. It exists for one reason: itms-services
//  is handled by iOS's own installer process, which requires HTTPS from a
//  hostname the device can both resolve and verify.
//
//  The hostname comes from backloop.dev, whose every subdomain resolves to
//  127.0.0.1. The certificate used to come from there too, already trusted by
//  every device on earth, which made this whole screen a formality. That is
//  over - see BackloopProvisioner for why it cannot be brought back - and what
//  the domain publishes now is self-signed.
//
//  Which means the trust step is real, and the user has to take it: an app
//  cannot add anything to the system trust store, because
//  SecTrustSettingsSetTrustSettings is macOS-only. `trustInstallURL` is where
//  they take it, once per device.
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

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            // Describes what is actually available now that the backloop-only
            // rewrite removed the .p12 import flow this used to point at -
            // there is no "Settings › Installation" action left to take
            // beyond retrying, since fetching the shared certificate is
            // automatic and has no manual step of its own.
            return "The install certificate could not be fetched from backloop.dev. "
                 + "Check your connection and try again from Settings › Installation."
        case .wrongPassword:
            return "Incorrect password for the TLS certificate bundle."
        case .malformed(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "The TLS bundle could not be read\(message.map { ": \($0)" } ?? " (error \(status))")."
        case .noIdentityFound:
            return "The bundle contains no identity. Export it with both the certificate and its private key."
        }
    }
}

// MARK: - Store

@MainActor
final class TLSIdentityStore: ObservableObject {

    private enum Key {
        static let commonName = "install.tls.commonName"
        static let importedAt = "install.tls.importedAt"
        static let expiresAt = "install.tls.expiresAt"
    }

    private static let keychainAccount = "app.rubidium.tls.server"
    private static let p12Service = "app.rubidium.tls.p12"
    private static let passwordService = "app.rubidium.tls.password"

    /// The domain the certificate is issued for, whose public DNS A record
    /// resolves to 127.0.0.1. Fixed: the certificate is a wildcard that only
    /// covers this name, so letting it be edited could only ever break the
    /// handshake.
    let hostname = BackloopProvisioner.hostname

    @Published private(set) var commonName: String?
    @Published private(set) var importedAt: Date?

    /// Leaf expiry, when known, so the certificate can be replaced before the
    /// installer starts rejecting it.
    @Published private(set) var expiresAt: Date?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.commonName = defaults.string(forKey: Key.commonName)
        self.importedAt = defaults.object(forKey: Key.importedAt) as? Date
        self.expiresAt = defaults.object(forKey: Key.expiresAt) as? Date
    }

    /// Nothing stored yet, or a leaf within a day of expiry.
    var needsRefresh: Bool {
        guard commonName != nil else { return true }
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSinceNow < 24 * 60 * 60
    }

    var isConfigured: Bool { commonName != nil }

    /// Where the user installs the certificate so iOS will trust it.
    ///
    /// Not tracked as a "done" flag anywhere: whether the device actually
    /// trusts the certificate is a fact about the device, and asking the user
    /// to tell us is both unreliable and unnecessary when the diagnostics'
    /// handshake check answers it for real.
    var trustInstallURL: URL { BackloopProvisioner.installURL }

    // MARK: Provisioning

    /// Fetches the shared backloop.dev certificate and stores it.
    ///
    /// This is the only way an identity gets here. The hostname it serves
    /// already resolves to 127.0.0.1 for everyone, so there is still nothing
    /// to own, buy or point at anything - only the one-time trust install that
    /// a self-signed certificate cannot avoid.
    @discardableResult
    func adoptSharedCertificate() async throws -> String {
        let backloop = try await BackloopProvisioner.fetch()

        // Validate before storing, so a bad download cannot replace a working
        // certificate with one that will fail at handshake time.
        let identity = try Self.parse(data: backloop.p12Data, password: backloop.password)

        try KeychainStore.storeRaw(data: backloop.p12Data,
                                   service: Self.p12Service,
                                   account: Self.keychainAccount)
        try KeychainStore.storeRaw(data: Data(backloop.password.utf8),
                                   service: Self.passwordService,
                                   account: Self.keychainAccount)

        commonName = identity.commonName
        importedAt = Date()
        expiresAt = backloop.expiresAt

        defaults.set(identity.commonName, forKey: Key.commonName)
        defaults.set(importedAt, forKey: Key.importedAt)
        defaults.set(backloop.expiresAt, forKey: Key.expiresAt)

        return identity.commonName
    }

    /// Fetches the certificate when there is none, or when the stored one is
    /// about to expire.
    ///
    /// Silent by design: this runs before an install, where the accurate thing
    /// to report is whatever the install itself hits. A failure here is left
    /// to surface as the handshake error it causes.
    func ensureCertificate() async {
        guard needsRefresh else { return }
        try? await adoptSharedCertificate()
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
