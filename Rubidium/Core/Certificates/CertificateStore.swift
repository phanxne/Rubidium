//
//  CertificateStore.swift
//  Rubidium
//
//  Owns the imported cert/profile pairs: Keychain for the secrets, Core Data
//  for the metadata the dashboard shows, and the profile file on disk.
//

import Combine
import CoreData
import Foundation

// MARK: - View model

struct StoredCertificate: Identifiable, Equatable, Sendable {

    enum Status: Sendable {
        case valid(daysRemaining: Int)
        case expiringSoon(daysRemaining: Int)
        case expired
        case unknown

        /// Matches the plan's red / yellow / green badge.
        var isCritical: Bool {
            if case .expired = self { return true }
            return false
        }

        var isWarning: Bool {
            if case .expiringSoon = self { return true }
            return false
        }
    }

    /// Days-to-expiry below which the dashboard warns and the launch banner appears.
    static let warningThresholdDays = 14

    let id: UUID
    let name: String
    let teamIdentifier: String?
    let appIdentifier: String?
    let expirationDate: Date?
    let createdAt: Date
    let keychainAccount: String
    /// Wrapper the identity was imported in, which decides the filename its key
    /// is staged under at sign time.
    let format: SigningIdentityFormat
    let profileFilename: String
    let provisionedDeviceCount: Int
    let entitlementKeys: [String]
    var isDefault: Bool

    var profileURL: URL { Paths.profiles.appendingPathComponent(profileFilename) }

    var daysRemaining: Int? {
        guard let expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day
    }

    var status: Status {
        guard let expirationDate else { return .unknown }
        // Checked against the date directly, before the day-count arithmetic:
        // `Calendar.dateComponents([.day], ...)` truncates toward zero, so an
        // expiry between one second and 24 hours in the past yields `0`, not
        // `-1` - `days < 0` below never caught that window, and it reported
        // as "Expires today" for a certificate that had already lapsed.
        guard expirationDate > Date() else { return .expired }
        guard let days = daysRemaining else { return .unknown }
        if days <= Self.warningThresholdDays { return .expiringSoon(daysRemaining: days) }
        return .valid(daysRemaining: days)
    }

    /// Bundle-ID pattern the profile covers, e.g. "com.example.*" or "*".
    var bundleIdentifierPattern: String? {
        guard let appIdentifier else { return nil }
        guard let dot = appIdentifier.firstIndex(of: ".") else { return appIdentifier }
        return String(appIdentifier[appIdentifier.index(after: dot)...])
    }
}

// MARK: - Store

@MainActor
final class CertificateStore: ObservableObject {

    @Published private(set) var certificates: [StoredCertificate] = []

    /// Raised at import when the identity's certificate is not listed in the
    /// profile's DeveloperCertificates. Not fatal - the user may have a reason -
    /// but it is the single most common cause of a confusing signing failure.
    @Published var lastImportWarning: String?

    private let stack: CoreDataStack

    init(stack: CoreDataStack = .shared) {
        self.stack = stack
        reload()
    }

    // MARK: Reading

    func reload() {
        let request = CDCertificate.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]

        let rows = (try? stack.viewContext.fetch(request)) ?? []
        certificates = rows.map { row in
            StoredCertificate(
                id: row.id,
                name: row.name,
                teamIdentifier: row.teamIdentifier,
                appIdentifier: row.appIdentifier,
                expirationDate: row.expirationDate,
                createdAt: row.createdAt,
                keychainAccount: row.keychainAccount,
                // Identities imported before Rubidium read anything but a p12
                // have no recorded format, and were all p12s.
                format: row.keyFormat.flatMap(SigningIdentityFormat.init(rawValue:)) ?? .pkcs12,
                profileFilename: row.profileFilename,
                provisionedDeviceCount: Int(row.provisionedDeviceCount),
                entitlementKeys: decodeEntitlementKeys(row.entitlementsJSON),
                isDefault: row.isDefault
            )
        }
    }

    var defaultCertificate: StoredCertificate? {
        certificates.first { $0.isDefault } ?? certificates.first
    }

    /// Certificates that could sign the given bundle ID, best match first.
    func certificates(matching bundleIdentifier: String) -> [StoredCertificate] {
        certificates.sorted { lhs, rhs in
            let lhsExact = lhs.bundleIdentifierPattern == bundleIdentifier
            let rhsExact = rhs.bundleIdentifierPattern == bundleIdentifier
            if lhsExact != rhsExact { return lhsExact }
            return lhs.createdAt > rhs.createdAt
        }
    }

    /// Any certificate at or past the warning threshold, for the launch banner.
    var certificatesNeedingAttention: [StoredCertificate] {
        certificates.filter { $0.status.isCritical || $0.status.isWarning }
    }

    // MARK: Importing

    /// Imports one signing identity and the profile it signs against.
    ///
    /// `identityURL` is whatever file the user actually has - a .p12, a PEM
    /// bundle, or a bare private key. When it carries no certificate of its own
    /// the profile supplies one, so the user is never forced to produce a .p12.
    @discardableResult
    func importIdentity(identityURL: URL,
                        password: String,
                        profileURL: URL) throws -> StoredCertificate {

        // Read both files before writing anything, so a failure leaves no
        // half-imported state behind.
        let identityData = try readSecurityScoped(identityURL)
        let profileData = try readSecurityScoped(profileURL)

        let identity = try CertificateImporter.inspect(data: identityData, password: password)
        let profile = try ProvisioningProfile.parse(data: profileData)

        // Prefer whichever of the supplied certificates the profile actually
        // authorises - a PEM bundle usually carries the WWDR intermediate as
        // well, and picking that one would name the identity after Apple.
        let leaf = identity.certificateDERs.first { profile.developerCertificates.contains($0) }
            ?? identity.certificateDERs.first

        lastImportWarning = mismatchWarning(identity: identity, profile: profile)

        let id = UUID()
        let account = id.uuidString

        try KeychainStore.store(keyData: identity.keyData,
                                certificateDER: leaf,
                                password: password,
                                account: account)

        let profileFilename = "\(id.uuidString).mobileprovision"
        let storedProfileURL = Paths.profiles.appendingPathComponent(profileFilename)
        do {
            try profileData.write(to: storedProfileURL, options: [.atomic, .completeFileProtection])
        } catch {
            KeychainStore.delete(account: account)      // Do not orphan the secret.
            throw error
        }

        let context = stack.viewContext
        let row = CDCertificate(context: context)
        row.id = id
        // Prefer the profile's name - it is what the user chose in the portal -
        // and fall back to the certificate's common name.
        let commonName = leaf.flatMap(CertificateImporter.commonName(ofCertificateDER:))
        row.name = profile.name.isEmpty ? (commonName ?? "Unnamed Certificate") : profile.name
        row.keyFormat = identity.format.rawValue
        row.teamIdentifier = profile.teamIdentifier
            ?? commonName.flatMap(CertificateImporter.teamIdentifier(fromCommonName:))
        row.appIdentifier = profile.applicationIdentifier
        row.expirationDate = profile.expirationDate
        row.createdAt = Date()
        row.keychainAccount = account
        row.profileFilename = profileFilename
        row.provisionedDeviceCount = Int32(profile.provisionedDevices?.count ?? 0)
        row.entitlementsJSON = encodeEntitlementKeys(profile.interestingEntitlementKeys)
        row.isDefault = certificates.isEmpty

        // A failed save leaves nothing recorded, so the secret and the profile
        // written above would be orphaned: nothing would ever list or delete them.
        guard stack.saveViewContext() else {
            KeychainStore.delete(account: account)
            try? FileManager.default.removeItem(at: storedProfileURL)
            reload()
            throw CertificateStoreError.saveFailed
        }
        reload()


        guard let created = certificates.first(where: { $0.id == id }) else {
            throw CertificateStoreError.saveFailed
        }
        return created
    }

    // MARK: Mutating

    func setDefault(_ certificate: StoredCertificate) {
        let request = CDCertificate.fetchRequest()
        let rows = (try? stack.viewContext.fetch(request)) ?? []
        for row in rows {
            row.isDefault = (row.id == certificate.id)
        }
        stack.saveViewContext()
        reload()
    }

    func delete(_ certificate: StoredCertificate) {
        let request = CDCertificate.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", certificate.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            stack.viewContext.delete(row)
        }
        // If the row survives, so must the secret and profile it points at.
        guard stack.saveViewContext() else {
            reload()
            return
        }

        KeychainStore.delete(account: certificate.keychainAccount)
        try? FileManager.default.removeItem(at: certificate.profileURL)

        reload()

        // Keep exactly one default so signing never has to guess.
        if !certificates.isEmpty && !certificates.contains(where: { $0.isDefault }),
           let first = certificates.first {
            setDefault(first)
        }
    }

    // MARK: Signing material

    /// Pulls the secrets out of the Keychain for one signing run.
    func material(for certificate: StoredCertificate) throws -> CertificateMaterial {
        let (key, certificateDER, password) =
            try KeychainStore.material(account: certificate.keychainAccount)
        let profileData = try Data(contentsOf: certificate.profileURL)
        return CertificateMaterial(displayName: certificate.name,
                                   keyData: key,
                                   keyFileExtension: certificate.format.keyFileExtension,
                                   certificateDER: certificateDER,
                                   password: password,
                                   profileData: profileData)
    }

    func profile(for certificate: StoredCertificate) throws -> ProvisioningProfile {
        try ProvisioningProfile.parse(data: try Data(contentsOf: certificate.profileURL))
    }

    // MARK: Helpers

    /// Files chosen through .fileImporter live outside the sandbox and need an
    /// explicit access scope before they can be read.
    private func readSecurityScoped(_ url: URL) throws -> Data {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    /// Checks the imported certificates against the profile's authorised list.
    ///
    /// A mismatched identity/.mobileprovision pair is the most common cause of
    /// an otherwise inexplicable signing failure, and it is cheap to detect here
    /// rather than after a 60-second sign.
    ///
    /// An identity that arrived as a bare private key has nothing to compare, and
    /// is not suspicious: zsign will pair it against the profile's own
    /// certificates at sign time, which is the same check one step later.
    private func mismatchWarning(identity: ImportedIdentity,
                                 profile: ProvisioningProfile) -> String? {
        let authorized = profile.developerCertificates
        guard !authorized.isEmpty, !identity.certificateDERs.isEmpty else { return nil }
        guard !identity.certificateDERs.contains(where: authorized.contains) else { return nil }

        return "This certificate is not listed in the provisioning profile, so signing "
             + "will probably fail. Check that the certificate and .mobileprovision come "
             + "from the same Apple Developer account."
    }

    private func encodeEntitlementKeys(_ keys: [String]) -> String? {
        guard let data = try? JSONEncoder().encode(keys) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeEntitlementKeys(_ json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }
}

enum CertificateStoreError: LocalizedError {
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed: return "The certificate could not be saved."
        }
    }
}
