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
//  The hostname and the certificate both come from backloop.dev, which
//  publishes two: a publicly trusted Let's Encrypt wildcard and a self-signed
//  one. `BackloopProvisioner` prefers the first and explains at length why,
//  and `isPubliclyTrusted` records which one is actually stored.
//
//  That flag decides whether this screen has anything to ask for. With the
//  trusted certificate it does not - an install works with no setup at all.
//  With the self-signed fallback the trust step is real and unavoidable, since
//  an app cannot add anything to the system trust store
//  (SecTrustSettingsSetTrustSettings is macOS-only); `trustInstallURL` is
//  where the user takes it, once per device.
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
        let extras = Self.intermediates(in: certificateChain)
        if extras.isEmpty {
            return sec_identity_create(secIdentity)
        }
        return sec_identity_create_with_certificates(secIdentity, extras as CFArray)
    }

    /// The certificates to send *after* the leaf.
    ///
    /// `SecPKCS12Import` reports the validated chain, which starts with the leaf
    /// and ends at the root. The identity already supplies the leaf, so passing
    /// the whole chain sent it twice, and sent the self-signed root, which a
    /// client has no use for - it either trusts that root already or does not,
    /// and being handed a copy changes neither. What belongs here is the
    /// intermediates, which is what a client that has not cached them needs.
    static func intermediates(in chain: [SecCertificate]) -> [SecCertificate] {
        chain.dropFirst().filter { !isSelfSigned($0) }
    }

    private static func isSelfSigned(_ certificate: SecCertificate) -> Bool {
        guard let subject = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data?,
              let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data?
        else { return false }
        return subject == issuer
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
        static let publiclyTrusted = "install.tls.publiclyTrusted"
        static let generation = "install.tls.generation"
        static let fallbackReason = "install.tls.fallbackReason"
    }

    /// Bumped when the stored certificate should be thrown away and fetched
    /// again even though it has not expired.
    ///
    /// Needed exactly once so far, and the reason is the point: the
    /// self-signed certificate a previous version stored is valid until 2036,
    /// so `needsRefresh` would say no forever and a device that already has it
    /// would keep failing every install with a certificate iOS will not trust.
    /// Expiry alone cannot express "this was the wrong certificate".
    ///
    /// Three: a transient failure fetching the public pack could store the
    /// self-signed one, and anybody who hit that is stuck on it until 2036.
    private static let generation = 3

    /// How long a self-signed fallback is believed before the public pack is
    /// tried again. The fallback is for a pack that is gone; if it is back, or
    /// was never gone, nobody should be left on the worse certificate.
    private static let fallbackRecheck: TimeInterval = 60 * 60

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

    /// Whether the certificate now stored chains to a root the device already
    /// trusts.
    ///
    /// Drives whether the trust instructions are shown at all. They are three
    /// steps across two apps, and putting them in front of somebody whose
    /// installs already work teaches them that Rubidium asks for things it does
    /// not need. Defaults to true for a store written before this was recorded:
    /// the diagnostics' handshake is what settles it either way, and guessing
    /// "trusted" errs towards not nagging.
    @Published private(set) var isPubliclyTrusted = true

    /// Why the self-signed pack is in use, when it is.
    @Published private(set) var fallbackReason: String?

    /// A sentence for an install that is failing for the reason this explains,
    /// or nil when the public certificate is in use.
    var fallbackExplanation: String? {
        guard !isPubliclyTrusted else { return nil }
        return "Rubidium is using its self-signed fallback certificate"
             + (fallbackReason.map { " because: \($0)" } ?? ".")
    }

    /// Whether this device will actually complete a handshake with the
    /// install server.
    ///
    /// The only honest answer, and not one that can be derived from what is
    /// stored. `isPubliclyTrusted` says which certificate was downloaded, which
    /// is a good guess and nothing more: a self-signed one the user has already
    /// trusted works fine, and a publicly trusted one can still fail for
    /// reasons that have nothing to do with which pack it came from. Screens
    /// that decide what to ask of the user ask this instead.
    enum TrustState: Equatable {
        case unknown
        case checking
        case trusted
        case untrusted(String)
        /// The check could not connect, so it learned nothing about trust.
        case inconclusive(String)

        var isUntrusted: Bool {
            if case .untrusted = self { return true }
            return false
        }
    }

    @Published private(set) var trustState: TrustState = .unknown

    /// Stands the server up exactly as an install would and connects to it the
    /// way iOS's installer does.
    ///
    /// Costs one loopback handshake against a server that serves nothing, and
    /// settles a question that three screens were previously guessing at.
    func verifyTrust() async {
        guard isConfigured else {
            trustState = .unknown
            return
        }

        trustState = .checking

        let identity: TLSIdentity
        do {
            identity = try loadIdentity()
        } catch {
            trustState = .untrusted(error.localizedDescription)
            return
        }

        let server = LocalHTTPSServer()
        defer { server.stop() }

        let payload = ServedPayload(manifest: Data(),
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "none.ipa")
        do {
            let port = try await server.start(identity: identity, payload: payload)
            switch await TLSTrustProbe.verify(hostname: hostname, port: port) {
            case .success:
                trustState = .trusted
            case .failure(let error) where TLSTrustProbe.isTrustFailure(error):
                trustState = .untrusted(error.localizedDescription)
            case .failure(let error):
                trustState = .inconclusive(error.localizedDescription)
            }
        } catch {
            trustState = .untrusted(error.localizedDescription)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.commonName = defaults.string(forKey: Key.commonName)
        self.importedAt = defaults.object(forKey: Key.importedAt) as? Date
        self.expiresAt = defaults.object(forKey: Key.expiresAt) as? Date
        self.isPubliclyTrusted = defaults.object(forKey: Key.publiclyTrusted) as? Bool ?? true
        self.fallbackReason = defaults.string(forKey: Key.fallbackReason)
    }

    /// Nothing stored yet, a leaf within a day of expiry, or a certificate
    /// stored by a version that chose a different one.
    var needsRefresh: Bool {
        guard commonName != nil else { return true }
        guard defaults.integer(forKey: Key.generation) == Self.generation else { return true }
        guard let expiresAt else { return true }
        if expiresAt.timeIntervalSinceNow < 24 * 60 * 60 { return true }
        // A fallback is only ever a stopgap.
        if !isPubliclyTrusted {
            guard let importedAt else { return true }
            return Date().timeIntervalSince(importedAt) > Self.fallbackRecheck
        }
        return false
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
        isPubliclyTrusted = backloop.isPubliclyTrusted
        fallbackReason = backloop.fallbackReason

        defaults.set(backloop.fallbackReason, forKey: Key.fallbackReason)
        defaults.set(identity.commonName, forKey: Key.commonName)
        defaults.set(importedAt, forKey: Key.importedAt)
        defaults.set(backloop.expiresAt, forKey: Key.expiresAt)
        defaults.set(backloop.isPubliclyTrusted, forKey: Key.publiclyTrusted)
        defaults.set(Self.generation, forKey: Key.generation)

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
