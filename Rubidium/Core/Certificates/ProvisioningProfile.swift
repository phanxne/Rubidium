//
//  ProvisioningProfile.swift
//  Rubidium
//
//  Parses a .mobileprovision.
//
//  The file is a CMS (PKCS#7) signed blob wrapping an XML plist. The obvious
//  tool for that is Security.framework's CMSDecoder - but CMSDecoder is macOS
//  only and does not exist on iOS.
//
//  Since the payload is an unencrypted XML plist stored verbatim inside the
//  signature envelope, it can be located directly by its document bounds. This
//  is the standard approach for on-device tooling. Rubidium does not verify the
//  CMS signature: the file came from the user's own Files app, and zsign
//  re-validates the profile against the certificate when it signs.
//

import Foundation

struct ProvisioningProfile: Sendable {

    let name: String
    let uuid: String
    let teamName: String?
    let teamIdentifier: String?
    let appIDName: String?
    /// From Entitlements["application-identifier"], e.g. "ABCDE12345.com.example.app".
    let applicationIdentifier: String?
    let creationDate: Date?
    let expirationDate: Date?
    let entitlements: [String: Any]
    /// nil for a distribution profile that provisions all devices.
    let provisionedDevices: [String]?
    let provisionsAllDevices: Bool
    /// DER blobs of the certificates this profile authorises. Compared against
    /// an imported .p12 to catch a mismatched pair before the first sign.
    let developerCertificates: [Data]
    let platforms: [String]

    var developerCertificateCount: Int { developerCertificates.count }

    /// Raw profile bytes, handed to zsign as `-m`.
    let rawData: Data

    // MARK: Derived

    var daysUntilExpiry: Int? {
        guard let expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day
    }

    /// Whether this looks like a free Apple account's profile.
    ///
    /// Apple issues a personal-team profile for seven days and a paid one for
    /// a year, so the gap between issue and expiry separates them cleanly - and
    /// it is the profile's own dates that answer this, not the certificate's
    /// import date, which says only when Rubidium first saw it.
    ///
    /// What it decides: whether the free account's limits are worth putting on
    /// screen at all. On a paid certificate they are noise.
    var isPersonalTeam: Bool {
        guard let creationDate, let expirationDate else { return false }
        return expirationDate.timeIntervalSince(creationDate) <= 8 * 24 * 3600
    }

    var isExpired: Bool {
        guard let expirationDate else { return false }
        return expirationDate < Date()
    }

    /// The bundle-ID portion of the application identifier, prefix stripped.
    /// A wildcard profile yields "*", which matches any bundle ID.
    var bundleIdentifierPattern: String? {
        guard let applicationIdentifier else { return nil }
        guard let dot = applicationIdentifier.firstIndex(of: ".") else { return applicationIdentifier }
        return String(applicationIdentifier[applicationIdentifier.index(after: dot)...])
    }

    var isWildcard: Bool { bundleIdentifierPattern == "*" }

    /// Whether a bundle ID is covered by this profile.
    func matches(bundleIdentifier: String) -> Bool {
        guard let pattern = bundleIdentifierPattern else { return false }
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") {
            return bundleIdentifier.hasPrefix(String(pattern.dropLast(1)))
        }
        return pattern == bundleIdentifier
    }

    /// Entitlement keys, minus the two every profile carries and that carry no
    /// signal for the user.
    var interestingEntitlementKeys: [String] {
        let noise: Set<String> = ["application-identifier", "com.apple.developer.team-identifier"]
        return entitlements.keys.filter { !noise.contains($0) }.sorted()
    }
}

// MARK: - Parsing

enum ProvisioningProfileError: LocalizedError {
    case plistNotFound
    case plistMalformed(underlying: Error?)
    case missingRequiredField(String)

    var errorDescription: String? {
        switch self {
        case .plistNotFound:
            return "This does not look like a provisioning profile - no embedded property list was found."
        case .plistMalformed(let underlying):
            let reason = underlying.map { ": \($0.localizedDescription)" } ?? ""
            return "The provisioning profile's embedded property list could not be read\(reason)"
        case .missingRequiredField(let field):
            return "The provisioning profile is missing a required field (\(field))."
        }
    }
}

extension ProvisioningProfile {

    static func parse(data: Data) throws -> ProvisioningProfile {
        let plistData = try extractEmbeddedPlist(from: data)

        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: plistData,
                                                                options: [],
                                                                format: nil)
        } catch {
            throw ProvisioningProfileError.plistMalformed(underlying: error)
        }

        guard let plist = parsed as? [String: Any] else {
            throw ProvisioningProfileError.plistMalformed(underlying: nil)
        }

        guard let name = plist["Name"] as? String else {
            throw ProvisioningProfileError.missingRequiredField("Name")
        }
        guard let uuid = plist["UUID"] as? String else {
            throw ProvisioningProfileError.missingRequiredField("UUID")
        }

        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]

        // TeamIdentifier is an array; the first entry is the team ID.
        let teamIdentifier = (plist["TeamIdentifier"] as? [String])?.first
            ?? entitlements["com.apple.developer.team-identifier"] as? String

        let certificates = plist["DeveloperCertificates"] as? [Data] ?? []

        return ProvisioningProfile(
            name: name,
            uuid: uuid,
            teamName: plist["TeamName"] as? String,
            teamIdentifier: teamIdentifier,
            appIDName: plist["AppIDName"] as? String,
            applicationIdentifier: entitlements["application-identifier"] as? String,
            creationDate: plist["CreationDate"] as? Date,
            expirationDate: plist["ExpirationDate"] as? Date,
            entitlements: entitlements,
            provisionedDevices: plist["ProvisionedDevices"] as? [String],
            provisionsAllDevices: plist["ProvisionsAllDevices"] as? Bool ?? false,
            developerCertificates: certificates,
            platforms: plist["Platform"] as? [String] ?? [],
            rawData: data
        )
    }

    /// Locates the XML plist inside the CMS envelope.
    ///
    /// Scans for the document bounds rather than assuming a fixed offset, since
    /// the size of the signature header varies with the signing certificate.
    private static func extractEmbeddedPlist(from data: Data) throws -> Data {
        // Some tooling emits a bare plist with no CMS wrapper. Accept that too.
        if data.starts(with: Array("<?xml".utf8)) || data.starts(with: [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]) {
            return data
        }

        let opening = Data("<?xml".utf8)
        let closing = Data("</plist>".utf8)

        guard let start = data.range(of: opening)?.lowerBound else {
            throw ProvisioningProfileError.plistNotFound
        }
        // Search from the start marker so a stray "</plist>" in the signature
        // prologue cannot truncate the payload.
        guard let end = data.range(of: closing,
                                   options: [],
                                   in: start..<data.endIndex)?.upperBound else {
            throw ProvisioningProfileError.plistNotFound
        }

        return data.subdata(in: start..<end)
    }
}
