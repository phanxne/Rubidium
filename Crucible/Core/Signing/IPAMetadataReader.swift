//
//  IPAMetadataReader.swift
//  Crucible
//
//  Pulls an IPA's identity out of its Info.plist without extracting the archive.
//

import Foundation

struct IPAMetadata: Sendable {
    let displayName: String
    let bundleIdentifier: String?
    let version: String?
    let buildVersion: String?
    let minimumOSVersion: String?
}

enum IPAMetadataError: LocalizedError {
    case infoPlistNotFound
    case unreadable

    var errorDescription: String? {
        switch self {
        case .infoPlistNotFound:
            return "No app bundle was found inside the IPA."
        case .unreadable:
            return "The IPA's Info.plist could not be read."
        }
    }
}

enum IPAMetadataReader {

    static func read(ipa url: URL) throws -> IPAMetadata {
        var bytes: UnsafeMutableRawPointer?
        var length: Int = 0

        let status = crucible_copy_app_info_plist(url.path, &bytes, &length)
        guard status == CRZOk.rawValue, let bytes, length > 0 else {
            throw IPAMetadataError.infoPlistNotFound
        }
        defer { crucible_free(bytes) }

        let data = Data(bytes: bytes, count: length)

        guard let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                      options: [],
                                                                      format: nil),
              let info = plist as? [String: Any] else {
            throw IPAMetadataError.unreadable
        }

        let name = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent

        return IPAMetadata(displayName: name,
                           bundleIdentifier: info["CFBundleIdentifier"] as? String,
                           version: info["CFBundleShortVersionString"] as? String,
                           buildVersion: info["CFBundleVersion"] as? String,
                           minimumOSVersion: info["MinimumOSVersion"] as? String)
    }
}
