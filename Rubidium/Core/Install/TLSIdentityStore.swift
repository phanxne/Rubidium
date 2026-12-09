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
//  The certificate is made on this device. `LocalCA` mints a root that
//  belongs to this phone alone and signs a certificate for `localhost` with it;
//  the person trusts the root once, and from then on installs are served over
//  HTTPS with nothing fetched and nothing shared. A publicly trusted
//  certificate for a name that points at the device cannot exist, because
//  handing one out means publishing its private key and every CA must then
//  revoke it.
//
//  An app cannot add a certificate to the system trust store
//  (SecTrustSettingsSetTrustSettings is macOS-only), so the trust step is real
//  and unavoidable: `trustProfileData()` is the profile the person installs,
//  once per device, and `verifyTrust()` is how the app finds out whether they
//  did.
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
        // The leaf alone, as Feather sends it. iOS fetches an intermediate it was
        // not given from the address in the leaf, which is how Feather's installs
        // validate. This used to send the whole chain, which is the more robust
        // thing to do - it works with no network to fetch from - and which Feather
        // does not do. It was changed because the aim is to behave as Feather does
        // where Feather is known to work, and that is the one place this will rely
        // on the phone being online during an install.
        sec_identity_create(secIdentity)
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
            return "The install certificate has not been created yet. "
                 + "Open Settings › Installation and try again."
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
        static let generation = "install.tls.generation"
    }

    /// Bumped when the stored certificate should be thrown away and made again
    /// even though it has not expired.
    ///
    /// Four: earlier certificates were a shared public one that has since been
    /// revoked, and expiry alone would have kept using them for months.
    private static let generation = 4

    private static let keychainAccount = "app.rubidium.tls.server"
    private static let p12Service = "app.rubidium.tls.p12"
    private static let passwordService = "app.rubidium.tls.password"
    private static let rootCertificateService = "app.rubidium.ca.certificate"
    private static let rootKeyService = "app.rubidium.ca.key"

    /// The name the installer reaches the server by, and the one the
    /// certificate is issued for. Fixed: it resolves to this device by
    /// definition, so there is no DNS in the way.
    let hostname = LocalCA.hostname

    @Published private(set) var commonName: String?
    @Published private(set) var importedAt: Date?

    /// Leaf expiry, when known, so the certificate can be replaced before the
    /// installer starts rejecting it.
    @Published private(set) var expiresAt: Date?

    /// Whether this device will actually complete a handshake with the
    /// install server.
    ///
    /// The only honest answer, and not one that can be derived from what is
    /// stored: the root is this device's own, so whether it is trusted is a fact
    /// about the device that only a handshake can settle. Screens that decide
    /// what to ask of the user ask this.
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

        // The host an install would actually use, so this answers for that and not
        // for a name the phone may not be able to reach.
        let host = await LocalAddress.chooseFullyLocalHost().host
        let identity: TLSIdentity
        do {
            identity = try await self.identity(forHost: host)
        } catch {
            // Not being able to build the identity says nothing about whether
            // the device trusts the root.
            trustState = .inconclusive(error.localizedDescription)
            return
        }

        let server = LocalHTTPSServer()
        defer { server.stop() }

        let payload = ServedPayload(manifest: Data(),
                                    ipaURL: URL(fileURLWithPath: "/dev/null"),
                                    ipaName: "none.ipa")
        do {
            let port = try await server.start(identity: identity, payload: payload)
            switch await TLSTrustProbe.verify(hostname: host, port: port) {
            case .success:
                trustState = .trusted
            case .failure(let error) where TLSTrustProbe.isTrustFailure(error):
                trustState = .untrusted(error.localizedDescription)
            case .failure(let error):
                trustState = .inconclusive(error.localizedDescription)
            }
        } catch {
            // The server failing to start (port range busy, listener timeout) is
            // not a trust failure either; only the probe's TLS errors are.
            trustState = .inconclusive(error.localizedDescription)
        }
    }

    private let defaults: UserDefaults

    /// Per-host leaf identities already built. `SecPKCS12Import` puts the key and
    /// certificate it imports into the app's keychain and iOS offers no
    /// memory-only import, so every parse leaves items behind. Reusing one leaf
    /// per host keeps repeated installs and trust checks from piling them up.
    private var leafCache: [String: (identity: TLSIdentity, madeAt: Date)] = [:]
    private static let leafCacheLifetime: TimeInterval = 6 * 60 * 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.commonName = defaults.string(forKey: Key.commonName)
        self.importedAt = defaults.object(forKey: Key.importedAt) as? Date
        self.expiresAt = defaults.object(forKey: Key.expiresAt) as? Date
    }

    /// Nothing stored yet, a leaf within a month of expiry, or a certificate
    /// made by a version that chose a different kind.
    ///
    /// A month and not a day: the root is the thing that was trusted, so a new
    /// leaf costs nothing, and there is no reason to cut it fine.
    var needsRefresh: Bool {
        guard commonName != nil else { return true }
        guard defaults.integer(forKey: Key.generation) == Self.generation else { return true }
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSinceNow < 30 * 24 * 60 * 60
    }

    var isConfigured: Bool { commonName != nil }

    /// Whether an install can be started. The simulator installs through
    /// sim-installd, which needs no certificate to serve with.
    var isReadyToInstall: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return isConfigured
        #endif
    }

    /// The profile that installs this device's root certificate.
    ///
    /// Not tracked as a "done" flag anywhere: whether the device actually
    /// trusts the root is a fact about the device, and asking the user to tell
    /// us is both unreliable and unnecessary when the handshake check answers it
    /// for real.
    func trustProfileData() throws -> Data {
        try LocalCA.trustProfile(root: try loadOrCreateRoot())
    }

    /// The root certificate, DER. Exposed so a test can verify the server's
    /// chain against exactly the anchor a person would trust.
    func rootCertificateDER() throws -> Data {
        try LocalCA.der(ofCertificatePEM: try loadOrCreateRoot().certificatePEM)
    }

    /// Writes the profile where the share sheet can hand it to Files.
    func trustProfileFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Rubidium Local Install.mobileconfig")
        try trustProfileData().write(to: url, options: .atomic)
        return url
    }

    // MARK: Provisioning

    private func loadOrCreateRoot() throws -> LocalCA.Root {
        // Only a missing item means "no root yet". Any other failure - the device
        // being locked (the items are WhenUnlockedThisDeviceOnly), a damaged item,
        // an unexpected status - says nothing about whether a root exists, and
        // replacing it would orphan the one the person already trusted.
        func read(_ service: String) throws -> Data? {
            do {
                return try KeychainStore.readRaw(service: service, account: Self.keychainAccount)
            } catch KeychainError.itemNotFound {
                return nil
            }
        }
        let certificate = try read(Self.rootCertificateService)
        let key = try read(Self.rootKeyService)
        if let certificate, let key {
            guard let certificatePEM = String(data: certificate, encoding: .utf8),
                  let keyPEM = String(data: key, encoding: .utf8)
            else { throw KeychainError.dataCorrupted }
            return LocalCA.Root(certificatePEM: certificatePEM, keyPEM: keyPEM)
        }

        let root = try LocalCA.makeRoot()
        // Key first, certificate last: the certificate is what the load above
        // checks, so a write that dies in between leaves a pair that is simply
        // rebuilt, never a certificate whose key belongs to a different root.
        try KeychainStore.storeRaw(data: Data(root.keyPEM.utf8),
                                   service: Self.rootKeyService,
                                   account: Self.keychainAccount)
        try KeychainStore.storeRaw(data: Data(root.certificatePEM.utf8),
                                   service: Self.rootCertificateService,
                                   account: Self.keychainAccount)
        return root
    }

    /// Makes the server certificate from this device's root and stores it.
    ///
    /// The root is made once and kept, because it is what the person trusts;
    /// the leaf under it is replaced whenever it nears expiry without asking
    /// anybody for anything.
    @discardableResult
    func adoptLocalCertificate() async throws -> String {
        let root = try loadOrCreateRoot()
        let leaf = try LocalCA.issueLeaf(from: root)
        let password = UUID().uuidString
        let p12 = try LocalCA.makePKCS12(leaf: leaf, root: root, password: password)

        // Validate before storing, so a bad bundle cannot replace a working one.
        let identity = try Self.parse(data: p12, password: password)

        try KeychainStore.storeRaw(data: p12,
                                   service: Self.p12Service,
                                   account: Self.keychainAccount)
        try KeychainStore.storeRaw(data: Data(password.utf8),
                                   service: Self.passwordService,
                                   account: Self.keychainAccount)

        commonName = identity.commonName
        importedAt = Date()
        expiresAt = leaf.notAfter

        defaults.set(identity.commonName, forKey: Key.commonName)
        defaults.set(importedAt, forKey: Key.importedAt)
        defaults.set(leaf.notAfter, forKey: Key.expiresAt)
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
        try? await adoptLocalCertificate()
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

    /// An identity whose certificate names `host`.
    ///
    /// For `localhost` that is the stored one. For an address it is a fresh leaf
    /// under the same root, made now and not stored: the address changes with the
    /// network, the root is what the person trusted, and a leaf costs a key
    /// generation.
    func loadIdentity(forHost host: String) throws -> TLSIdentity {
        if host == LocalCA.hostname || host == "127.0.0.1" || host == "::1" {
            return try loadIdentity()
        }
        if let cached = cachedLeaf(for: host) { return cached }
        let root = try loadOrCreateRoot()
        let identity = try Self.makeLeafIdentity(root: root, host: host)
        leafCache[host] = (identity, Date())
        return identity
    }

    private func cachedLeaf(for host: String) -> TLSIdentity? {
        guard let entry = leafCache[host],
              -entry.madeAt.timeIntervalSinceNow < Self.leafCacheLifetime
        else { return nil }
        return entry.identity
    }

    /// The same, with the key generation and PKCS#12 work done off the main
    /// actor: together they cost a noticeable fraction of a second on an older
    /// phone, and the callers are all on screen.
    func identity(forHost host: String) async throws -> TLSIdentity {
        if host == LocalCA.hostname || host == "127.0.0.1" || host == "::1" {
            return try loadIdentity()
        }
        if let cached = cachedLeaf(for: host) { return cached }
        let root = try loadOrCreateRoot()
        let identity = try await Task.detached(priority: .userInitiated) {
            try Self.makeLeafIdentity(root: root, host: host)
        }.value
        leafCache[host] = (identity, Date())
        return identity
    }

    private nonisolated static func makeLeafIdentity(root: LocalCA.Root, host: String) throws -> TLSIdentity {
        let leaf = try LocalCA.issueLeaf(from: root, addresses: [host])
        let password = UUID().uuidString
        let p12 = try LocalCA.makePKCS12(leaf: leaf, root: root, password: password)
        return try parse(data: p12, password: password)
    }

    // MARK: Parsing

    private nonisolated static func parse(data: Data, password: String) throws -> TLSIdentity {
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
