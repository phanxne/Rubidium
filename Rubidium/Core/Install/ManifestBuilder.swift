//
//  ManifestBuilder.swift
//  Rubidium
//
//  Builds the OTA install manifest that itms-services fetches.
//
//  The format is fixed and unforgiving: iOS rejects the install with no useful
//  message if `bundle-identifier` does not match the signed IPA exactly, so the
//  identifier passed here must be the one after any bundle-ID rewriting, not
//  the app's original.
//
//  Laid out as Feather lays out its own, which is known to install on the same
//  devices: three assets (the package, a display image, a full-size image) and
//  an install URL that embeds the manifest URL as it is.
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
    ///   - displayImageURL: the small image the installer's prompt draws.
    ///   - fullSizeImageURL: the large one.
    static func make(bundleIdentifier: String,
                     bundleVersion: String,
                     title: String,
                     ipaURL: URL,
                     displayImageURL: URL? = nil,
                     fullSizeImageURL: URL? = nil) -> Data? {

        // This comment used to say the images were left out on purpose because
        // the installer "blocks on fetching them". That was an inference, and it
        // was backwards: Feather's manifests include both and install fine on
        // the same devices, so a manifest without them is the unproven one.
        var assets: [[String: Any]] = [[
            "kind": "software-package",
            "url": ipaURL.absoluteString
        ]]
        if let displayImageURL {
            assets.append(["kind": "display-image", "url": displayImageURL.absoluteString])
        }
        if let fullSizeImageURL {
            assets.append(["kind": "full-size-image", "url": fullSizeImageURL.absoluteString])
        }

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
    /// The manifest URL is embedded as it is, not percent-encoded - which is how
    /// Feather builds it. The slashes in a URL are legal in a query, and an
    /// encoded one is a form iOS's handler has to decode first, which is one more
    /// thing to go wrong in the one step that gives no error back.
    static func installURL(manifestURL: URL) -> URL? {
        URL(string: "itms-services://?action=download-manifest&url=\(manifestURL.absoluteString)")
    }

    // MARK: Semi Local

    /// The install URL for Semi Local mode: iOS is told to fetch its manifest from
    /// the configured endpoint, which builds one that points at the IPA on this
    /// device.
    ///
    /// Built exactly as Feather builds it, including the part that looks like a
    /// mistake: the whole service URL is percent-encoded once for use as a query,
    /// and then again so that every character - the `%`s included - survives
    /// being passed as the `url` of the `itms-services` link. iOS undoes one
    /// layer when it reads the link, leaving the once-encoded URL it fetches.
    static func externalInstallURL(endpoint: URL,
                                   bundleIdentifier: String,
                                   name: String,
                                   version: String,
                                   ipaURL: URL) -> URL? {
        let base = endpoint.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "?"))
        // The once-encoded service URL is assembled piece by piece so each value
        // is escaped exactly one time. Encoding the finished string would leave
        // `&`, `=`, `+` and `?` alone (`.urlQueryAllowed` allows them), so a
        // title like "Tom & Jerry" would split into a second query parameter on
        // the service's side; escaping values first and then encoding the whole
        // string would escape their `%` a second time, and the service would
        // read "Tom%20%26%20Jerry" as the title.
        guard let encodedBase = base.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedIPA = ipaURL.absoluteString
                  .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        else { return nil }

        let once = encodedBase
            + "?bundleid=\(queryValue(bundleIdentifier))&name=\(queryValue(name))&version=\(queryValue(version))"
            + "&fetchurl=\(encodedIPA)"

        guard let twice = once.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }

        return URL(string: "itms-services://?action=download-manifest&url=\(twice)")
    }

    private static func queryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// The page the Safari view loads: nothing but a redirect to the install link.
    static func installPage(redirectingTo installURL: URL) -> Data {
        Data("""
        <html style="background-color: black;">
        <script type="text/javascript">window.location="\(installURL.absoluteString)"</script>
        </html>
        """.utf8)
    }
}

