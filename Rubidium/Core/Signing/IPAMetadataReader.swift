//
//  IPAMetadataReader.swift
//  Rubidium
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
    /// Candidate icon base filenames (no extension or scale suffix), largest
    /// declared size first. Most specific source first: CFBundleIcons'
    /// primary icon, then the legacy top-level keys older apps still use.
    let iconCandidates: [String]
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

        let status = rubidium_copy_app_info_plist(url.path, &bytes, &length)
        guard status == CRZOk.rawValue, let bytes, length > 0 else {
            throw IPAMetadataError.infoPlistNotFound
        }
        defer { rubidium_free(bytes) }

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
                           minimumOSVersion: info["MinimumOSVersion"] as? String,
                           iconCandidates: iconCandidates(from: info))
    }

    /// Icon base names are listed smallest-first by convention when an app
    /// declares more than one, so this is reversed to try the largest first.
    private static func iconCandidates(from info: [String: Any]) -> [String] {
        var candidates: [String] = []

        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let files = info["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let file = info["CFBundleIconFile"] as? String {
            candidates.append(file)
        }

        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }
}
