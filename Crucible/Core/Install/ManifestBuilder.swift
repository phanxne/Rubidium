//
//  ManifestBuilder.swift
//  Crucible
//
//  Builds the OTA install manifest that itms-services fetches.
//
//  The format is fixed and unforgiving: iOS rejects the install with no useful
//  message if `bundle-identifier` does not match the signed IPA exactly, so the
//  identifier passed here must be the one after any bundle-ID rewriting, not
//  the app's original.
//

import Foundation

enum ManifestBuilder {

    /// Builds `manifest.plist`.
    ///
    /// - Parameters:
    ///   - bundleIdentifier: identifier of the *signed* app.
    ///   - bundleVersion: CFBundleShortVersionString of the signed app.
    ///   - title: name shown in the system install prompt.
    ///   - ipaURL: absolute HTTPS URL the installer will fetch the IPA from.
    static func make(bundleIdentifier: String,
                     bundleVersion: String,
                     title: String,
                     ipaURL: URL) -> Data? {

        // display-image and full-size-image are optional for a software
        // package. They are omitted deliberately: the installer blocks on
        // fetching them, and an unreachable icon URL would stall the install.
        let assets: [[String: Any]] = [[
            "kind": "software-package",
            "url": ipaURL.absoluteString
        ]]

        let item: [String: Any] = [
            "assets": assets,
            "metadata": [
                "bundle-identifier": bundleIdentifier,
                "bundle-version": bundleVersion,
                "kind": "software",
                "title": title
            ]
        ]

        let manifest: [String: Any] = ["items": [item]]

        return try? PropertyListSerialization.data(fromPropertyList: manifest,
                                                    format: .xml,
                                                    options: 0)
    }

    /// The URL handed to `UIApplication.open`.
    ///
    /// The manifest URL is percent-encoded as a query parameter; leaving the
    /// scheme's slashes unescaped makes Safari drop everything after them.
    static func installURL(manifestURL: URL) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")

        guard let encoded = manifestURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }

        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }
}
