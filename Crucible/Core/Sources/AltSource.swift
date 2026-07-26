//
//  AltSource.swift
//  Crucible
//
//  AltStore source ("repo") schema.
//
//  Written against real repositories rather than only the documentation,
//  because live sources disagree with the spec in ways that matter:
//
//    * `identifier` is frequently absent - the URL is the real identity.
//    * `screenshots` appears as [String], [{imageURL,width,height}] and
//      {iphone:[...], ipad:[...]}; older sources use `screenshotURLs` instead.
//    * Many apps carry BOTH flat version fields and a `versions` array, with
//      the same data duplicated. `versions` wins.
//    * `appPermissions.privacy` is a dictionary in some sources and an empty
//      array in others. Both must decode.
//    * `size` is usually a number but occasionally a string.
//
//  Decoding is deliberately forgiving: one malformed app must not discard an
//  entire repository.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Screenshots

struct Screenshot: Codable, Hashable, Identifiable {
    let url: URL
    let width: Int?
    let height: Int?

    var id: String { url.absoluteString }

    /// Aspect ratio when the source declares one. iPad screenshots always do.
    var aspectRatio: Double? {
        guard let width, let height, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

/// Screenshots split by device family, as AltStore models them.
struct ScreenshotSet: Codable, Hashable {
    var iphone: [Screenshot] = []
    var ipad: [Screenshot] = []

    var isEmpty: Bool { iphone.isEmpty && ipad.isEmpty }

    /// Screenshots for the running device, falling back to the other family
    /// when only one is provided.
    func forCurrentDevice() -> [Screenshot] {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { return ipad.isEmpty ? iphone : ipad }
        return iphone.isEmpty ? ipad : iphone
    }
}

// MARK: - Permissions

struct AltAppPermissions: Codable, Hashable {
    /// Entitlement identifiers the app declares.
    var entitlements: [String] = []
    /// Usage-description keys mapped to their explanation.
    var privacy: [String: String] = [:]

    var isEmpty: Bool { entitlements.isEmpty && privacy.isEmpty }
}

// MARK: - Version

struct AltAppVersion: Codable, Hashable, Identifiable {
    var version: String
    var buildVersion: String?
    var marketingVersion: String?
    var date: Date?
    var localizedDescription: String?
    var downloadURL: URL
    var size: Int64
    var minOSVersion: String?
    var maxOSVersion: String?
    /// Present in some sources; not verified by Crucible, but shown so the user
    /// can check it themselves if they care.
    var sha256: String?

    var id: String { "\(version)-\(buildVersion ?? "")-\(downloadURL.absoluteString)" }

    /// What AltStore shows as the version label.
    var displayVersion: String {
        if let marketingVersion, !marketingVersion.isEmpty { return marketingVersion }
        if let buildVersion, !buildVersion.isEmpty { return "\(version) (\(buildVersion))" }
        return version
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    /// Whether this build can run on the device.
    var isCompatibleWithCurrentDevice: Bool {
        OSVersion.currentSatisfies(minimum: minOSVersion, maximum: maxOSVersion)
    }
}

// MARK: - App

struct AltApp: Codable, Hashable, Identifiable {
    var name: String
    var bundleIdentifier: String
    var developerName: String?
    var subtitle: String?
    var localizedDescription: String?
    var iconURL: URL?
    var tintColor: String?
    var category: String?
    var screenshots = ScreenshotSet()
    var permissions = AltAppPermissions()
    var versions: [AltAppVersion] = []
    /// Patreon-gated apps are listed and labelled, but Crucible does no Patreon
    /// authentication - the download will simply fail if it is really gated.
    var isPatreonGated = false

    var id: String { bundleIdentifier }

    /// AltStore's rule: the FIRST compatible entry in `versions` is the latest
    /// release, regardless of date. Sorting by date here would be wrong and is
    /// a common bug in third-party clients.
    var latestCompatibleVersion: AltAppVersion? {
        versions.first { $0.isCompatibleWithCurrentDevice } ?? versions.first
    }

    var latestVersion: AltAppVersion? { versions.first }
}

// MARK: - News

struct AltNewsItem: Codable, Hashable, Identifiable {
    var identifier: String
    var title: String
    var caption: String?
    var date: Date?
    var tintColor: String?
    var imageURL: URL?
    var url: URL?
    var appID: String?

    var id: String { identifier }
}

// MARK: - Source

struct AltSource: Codable, Hashable {
    var name: String
    /// Optional in practice: plenty of live sources omit it, so the URL is the
    /// real identity and this is only a hint.
    var identifier: String?
    var subtitle: String?
    var localizedDescription: String?
    var iconURL: URL?
    var headerURL: URL?
    var website: URL?
    var tintColor: String?
    var isNSFW = false
    var featuredAppIDs: [String] = []
    var apps: [AltApp] = []
    var news: [AltNewsItem] = []
    var patreonURL: URL?
}

// MARK: - OS version comparison

enum OSVersion {

    /// Parses "16", "16.4" or "16.4.1" into comparable components.
    static func components(_ string: String?) -> OperatingSystemVersion? {
        guard let string, !string.isEmpty else { return nil }
        let parts = string.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        return OperatingSystemVersion(majorVersion: parts[0],
                                      minorVersion: parts.count > 1 ? parts[1] : 0,
                                      patchVersion: parts.count > 2 ? parts[2] : 0)
    }

    static func currentSatisfies(minimum: String?, maximum: String?) -> Bool {
        let process = ProcessInfo.processInfo

        if let minimum = components(minimum),
           !process.isOperatingSystemAtLeast(minimum) {
            return false
        }

        // maxOSVersion is inclusive, so the device fails only when it is
        // strictly newer than the stated maximum.
        if let maximum = components(maximum) {
            let current = process.operatingSystemVersion
            let exceeds = (current.majorVersion, current.minorVersion, current.patchVersion)
                        > (maximum.majorVersion, maximum.minorVersion, maximum.patchVersion)
            if exceeds { return false }
        }

        return true
    }
}
