//
//  KeychainStore.swift
//  Crucible
//
//  Keychain storage for a signing identity: the key file, the certificate
//  that pairs with it, and the password that unlocks the key.
//
//  All are stored as kSecClassGenericPassword with
//  kSecAttrAccessibleWhenUnlockedThisDeviceOnly:
//    - ThisDeviceOnly keeps the certificate out of iCloud Keychain and device
//      backups, so an exported backup cannot leak a signing identity.
//    - WhenUnlocked means a background re-sign cannot run with the device
//      locked, which is the correct trade here.
//
//  The password is never written to disk in plaintext, and never leaves this
//  type except as an in-memory String handed straight to the signing pipeline.
//

import Foundation
import Security

enum KeychainError: LocalizedError {
    case unexpectedStatus(OSStatus)
    case itemNotFound
    case dataCorrupted

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            let message = SecCopyErrorMessageString(status, nil) as String?
            return "Keychain error \(status)\(message.map { ": \($0)" } ?? "")"
        case .itemNotFound:
            return "The certificate is no longer in the Keychain. Re-import it."
        case .dataCorrupted:
            return "The stored certificate could not be read."
        }
    }
}

enum KeychainStore {

    // Named for the p12 it used to be able to hold only. Renaming the service
    // would strand every identity imported before Crucible learned the other
    // formats, and the name is not visible anywhere a user looks.
    private static let keyService      = "app.crucible.certificate.p12"
    private static let certService     = "app.crucible.certificate.cert"
    private static let passwordService = "app.crucible.certificate.password"

    // MARK: - Write

    /// Stores one signing identity under a single account identifier.
    /// Overwrites any existing entry for that account.
    ///
    /// `certificateDER` is optional: an identity imported as a bare private key
    /// takes its certificate from the provisioning profile at sign time.
    static func store(keyData: Data,
                      certificateDER: Data?,
                      password: String,
                      account: String) throws {
        // No rollback on a failure partway through left the key (or the key
        // plus password) behind under an account nothing references: only
        // the *profile file* write failing was cleaned up, by the caller, in
        // `CertificateStore.importIdentity` - not a failure here. An orphaned
        // key is never reachable and never deleted, since deletion always
        // goes through the Core Data row that would have pointed at it.
        do {
            try set(data: keyData, service: keyService, account: account)
            try set(data: Data(password.utf8), service: passwordService, account: account)

            if let certificateDER {
                try set(data: certificateDER, service: certService, account: account)
            } else {
                // Clear any certificate left by a previous import on this
                // account, so a re-import can genuinely drop back to the
                // profile's copy.
                deleteRaw(service: certService, account: account)
            }
        } catch {
            delete(account: account)
            throw error
        }
    }

    // MARK: - Read

    static func keyData(account: String) throws -> Data {
        try get(service: keyService, account: account)
    }

    /// `nil` when the identity was imported without a certificate of its own.
    static func certificateDER(account: String) -> Data? {
        try? get(service: certService, account: account)
    }

    static func password(account: String) throws -> String {
        let data = try get(service: passwordService, account: account)
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainError.dataCorrupted
        }
        return string
    }

    /// Everything the signing pipeline needs, in one read.
    static func material(account: String) throws -> (key: Data, certificateDER: Data?, password: String) {
        (try keyData(account: account),
         certificateDER(account: account),
         try password(account: account))
    }

    // MARK: - Delete

    static func delete(account: String) {
        for service in [keyService, certService, passwordService] {
            let query: [String: Any] = [
                kSecClass as String:       kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    // MARK: - Generic access
    //
    // Used by TLSIdentityStore for the install server's certificate, which is a
    // different secret with the same storage requirements.

    static func storeRaw(data: Data, service: String, account: String) throws {
        try set(data: data, service: service, account: account)
    }

    static func readRaw(service: String, account: String) throws -> Data {
        try get(service: service, account: account)
    }

    static func deleteRaw(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Primitives

    private static func set(data: Data, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Replace rather than update-or-add: the accessibility attribute is only
        // applied on insert, so an update could silently keep an older, weaker one.
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private static func get(service: String, account: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw KeychainError.dataCorrupted }
            return data
        case errSecItemNotFound:
            throw KeychainError.itemNotFound
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
