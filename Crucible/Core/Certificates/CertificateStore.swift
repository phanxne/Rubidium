//
//  CertificateStore.swift
//  Crucible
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
        guard let days = daysRemaining else { return .unknown }
        if days < 0 { return .expired }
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

    /// Raised at import when the p12's certificate is not listed in the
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

    @discardableResult
    func importPair(p12URL: URL,
                    password: String,
                    profileURL: URL) throws -> StoredCertificate {

        // Read both files before writing anything, so a failure leaves no
        // half-imported state behind.
        let p12Data = try readSecurityScoped(p12URL)
        let profileData = try readSecurityScoped(profileURL)

        let contents = try P12Importer.inspect(data: p12Data, password: password)
        let profile = try ProvisioningProfile.parse(data: profileData)

        lastImportWarning = mismatchWarning(certificate: contents, profile: profile)

        let id = UUID()
        let account = id.uuidString

        try KeychainStore.store(p12Data: p12Data, password: password, account: account)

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
        row.name = profile.name.isEmpty ? contents.commonName : profile.name
        row.teamIdentifier = profile.teamIdentifier ?? contents.teamIdentifierHint
        row.appIdentifier = profile.applicationIdentifier
        row.expirationDate = profile.expirationDate
        row.createdAt = Date()
        row.keychainAccount = account
        row.profileFilename = profileFilename
        row.provisionedDeviceCount = Int32(profile.provisionedDevices?.count ?? 0)
        row.entitlementsJSON = encodeEntitlementKeys(profile.interestingEntitlementKeys)
        row.isDefault = certificates.isEmpty

        stack.saveViewContext()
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
        stack.saveViewContext()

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
        let (p12, password) = try KeychainStore.material(account: certificate.keychainAccount)
        let profileData = try Data(contentsOf: certificate.profileURL)
        return CertificateMaterial(displayName: certificate.name,
                                   p12Data: p12,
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

    /// Checks the imported certificate against the profile's authorised list.
    ///
    /// A mismatched .p12/.mobileprovision pair is the most common cause of an
    /// otherwise inexplicable signing failure, and it is cheap to detect here
    /// rather than after a 60-second sign.
    private func mismatchWarning(certificate: P12Contents,
                                 profile: ProvisioningProfile) -> String? {
        let authorized = profile.developerCertificates
        guard !authorized.isEmpty else { return nil }
        guard !authorized.contains(certificate.certificateData) else { return nil }

        return "This certificate is not listed in the provisioning profile, so signing "
             + "will probably fail. Check that the .p12 and .mobileprovision come from "
             + "the same Apple Developer account."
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
