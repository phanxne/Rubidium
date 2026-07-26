//
//  KeychainStore.swift
//  Crucible
//
//  Keychain storage for the .p12 blob and its password.
//
//  Both are stored as kSecClassGenericPassword with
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

    private static let p12Service      = "app.crucible.certificate.p12"
    private static let passwordService = "app.crucible.certificate.password"

    // MARK: - Write

    /// Stores a certificate and its password under one account identifier.
    /// Overwrites any existing entry for that account.
    static func store(p12Data: Data, password: String, account: String) throws {
        try set(data: p12Data, service: p12Service, account: account)
        try set(data: Data(password.utf8), service: passwordService, account: account)
    }

    // MARK: - Read

    static func p12Data(account: String) throws -> Data {
        try get(service: p12Service, account: account)
    }

    static func password(account: String) throws -> String {
        let data = try get(service: passwordService, account: account)
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainError.dataCorrupted
        }
        return string
    }

    /// Both halves at once, for handing to the signing pipeline.
    static func material(account: String) throws -> (p12: Data, password: String) {
        (try p12Data(account: account), try password(account: account))
    }

    // MARK: - Delete

    static func delete(account: String) {
        for service in [p12Service, passwordService] {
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
