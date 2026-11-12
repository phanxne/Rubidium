//
//  AltSourceDecoding.swift
//  Rubidium
//
//  Hand-written decoding for the AltStore schema.
//
//  Synthesized Codable is not usable here: the same field appears under
//  different keys and in different shapes across live repositories, and a
//  single malformed app must not throw away the whole source. Every collection
//  is decoded element-wise through `Failable`, so bad entries are dropped and
//  the rest survives.
//

import Foundation

// MARK: - Infrastructure

/// String-keyed CodingKey, so keys can be written inline.
struct AnyKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int?

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.intValue = intValue; self.stringValue = String(intValue) }
    init(_ string: String) { self.stringValue = string }
    init(stringLiteral value: String) { self.stringValue = value }
}

/// Decodes to nil instead of throwing, so one bad element cannot fail an array.
struct Failable<Wrapped: Decodable>: Decodable {
    let value: Wrapped?
    init(from decoder: Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}

extension Array {
    /// Unwraps a `[Failable<T>]`, discarding entries that failed to decode.
    func compacted<T>() -> [T] where Element == Failable<T> {
        compactMap(\.value)
    }
}

// MARK: - Lenient accessors

extension KeyedDecodingContainer where Key == AnyKey {

    func string(_ key: String) -> String? {
        if let value = try? decode(String.self, forKey: AnyKey(key)) {
            return value.isEmpty ? nil : value
        }
        // A few sources put numbers where strings belong.
        if let value = try? decode(Int.self, forKey: AnyKey(key)) { return String(value) }
        if let value = try? decode(Double.self, forKey: AnyKey(key)) { return String(value) }
        return nil
    }

    /// First key present among several spellings of the same field.
    func string(anyOf keys: [String]) -> String? {
        for key in keys {
            if let value = string(key) { return value }
        }
        return nil
    }

    func url(_ key: String) -> URL? {
        guard let raw = string(key) else { return nil }
        return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func url(anyOf keys: [String]) -> URL? {
        for key in keys {
            if let value = url(key) { return value }
        }
        return nil
    }

    func bool(_ key: String) -> Bool? {
        if let value = try? decode(Bool.self, forKey: AnyKey(key)) { return value }
        if let value = try? decode(Int.self, forKey: AnyKey(key)) { return value != 0 }
        if let value = try? decode(String.self, forKey: AnyKey(key)) {
            return ["true", "yes", "1"].contains(value.lowercased())
        }
        return nil
    }

    /// `size` is normally a number but is a string in some sources.
    func int64(_ key: String) -> Int64? {
        if let value = try? decode(Int64.self, forKey: AnyKey(key)) { return value }
        if let value = try? decode(Double.self, forKey: AnyKey(key)) {
            // `Int64(Double)` traps outside the representable range, and a
            // trap is not something `Failable` can catch: one `1e30` in a
            // repository would take the whole app down on every launch.
            guard value.isFinite, abs(value) < 9.2e18 else { return nil }
            return Int64(value)
        }
        if let value = try? decode(String.self, forKey: AnyKey(key)) { return Int64(value) }
        return nil
    }

    func int(_ key: String) -> Int? {
        int64(key).map(Int.init)
    }

    func date(_ key: String) -> Date? {
        if let raw = try? decode(String.self, forKey: AnyKey(key)) {
            return AltDateParser.parse(raw)
        }
        // Epoch seconds, occasionally seen.
        if let seconds = try? decode(Double.self, forKey: AnyKey(key)) {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    func date(anyOf keys: [String]) -> Date? {
        for key in keys {
            if let value = date(key) { return value }
        }
        return nil
    }

    func stringArray(_ key: String) -> [String] {
        guard let items = try? decode([Failable<String>].self, forKey: AnyKey(key)) else { return [] }
        return items.compacted()
    }
}

// MARK: - Dates

enum AltDateParser {

    /// Sources use ISO 8601 with and without a time component, with and without
    /// fractional seconds. The documented examples include both
    /// "2023-02-17" and "2023-02-17T12:00:00-06:00".
    private static let isoWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let dateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dateTimeNoZone: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return isoWithFractional.date(from: trimmed)
            ?? iso.date(from: trimmed)
            ?? dateTimeNoZone.date(from: trimmed)
            ?? dateOnly.date(from: trimmed)
    }
}

// MARK: - Screenshots

private struct ScreenshotObject: Decodable {
    let imageURL: URL
    let width: Int?
    let height: Int?

    /// The URL arrives under three spellings, and one of them is our own.
    ///
    /// Sources say `imageURL`; a few say `imageUrl`. `url` is what `Screenshot`
    /// encodes itself as, which matters because a parsed source is cached as
    /// its decoded form - so a decoder that only reads `imageURL` parses a
    /// repository correctly once and then loses every screenshot the moment
    /// the app is relaunched and the cache is read back.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        guard let url = container.string(anyOf: ["imageURL", "imageUrl", "url"])
            .flatMap({ URL(string: $0) }) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath,
                      debugDescription: "A screenshot with no usable URL."))
        }
        imageURL = url
        width = try? container.decode(Int.self, forKey: "width")
        height = try? container.decode(Int.self, forKey: "height")
    }
}

private enum ScreenshotEntry: Decodable {
    case plain(URL)
    case described(ScreenshotObject)

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let raw = try? container.decode(String.self),
           let url = URL(string: raw) {
            self = .plain(url)
            return
        }
        self = .described(try ScreenshotObject(from: decoder))
    }

    var screenshot: Screenshot {
        switch self {
        case .plain(let url):
            return Screenshot(url: url, width: nil, height: nil)
        case .described(let object):
            return Screenshot(url: object.imageURL, width: object.width, height: object.height)
        }
    }
}

extension ScreenshotSet {

    init(from decoder: Decoder) throws {
        self.init()

        // Device-specific form: {"iphone": [...], "ipad": [...]}
        if let keyed = try? decoder.container(keyedBy: AnyKey.self) {
            iphone = Self.decodeList(from: keyed, key: "iphone")
            ipad   = Self.decodeList(from: keyed, key: "ipad")
            return
        }

        // Flat array form, either of URLs or of {imageURL,width,height}.
        if let container = try? decoder.singleValueContainer(),
           let entries = try? container.decode([Failable<ScreenshotEntry>].self) {
            iphone = entries.compacted().map(\.screenshot)
        }
    }

    private static func decodeList(from container: KeyedDecodingContainer<AnyKey>,
                                   key: String) -> [Screenshot] {
        guard let entries = try? container.decode([Failable<ScreenshotEntry>].self,
                                                   forKey: AnyKey(key)) else { return [] }
        return entries.compacted().map(\.screenshot)
    }
}

// MARK: - Permissions

extension AltAppPermissions {

    init(from decoder: Decoder) throws {
        self.init()
        guard let container = try? decoder.container(keyedBy: AnyKey.self) else { return }

        entitlements = Self.decodeEntitlements(container)

        privacy = Self.decodePrivacy(container)
    }

    /// `privacy` takes three shapes in the wild.
    ///
    /// A `{key: description}` dictionary is what this used to handle, and it
    /// is the only one it handled - which meant AltStore's own schema, an
    /// array of `{name, usageDescription}`, decoded to nothing at all. Every
    /// source published in the last few years uses the array, so the
    /// Permissions section was silently empty for almost everything.
    private static func decodePrivacy(
        _ container: KeyedDecodingContainer<AnyKey>
    ) -> [String: String] {
        if let mapping = try? container.decode([String: String].self, forKey: "privacy") {
            return mapping
        }

        struct NamedPrivacy: Decodable {
            let name: String
            let usageDescription: String?

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: AnyKey.self)
                // `type` is the 1.x spelling of the same field.
                guard let name = container.string(anyOf: ["name", "type"]) else {
                    throw DecodingError.dataCorrupted(
                        .init(codingPath: decoder.codingPath,
                              debugDescription: "A privacy permission with no name."))
                }
                self.name = name
                usageDescription = container.string(anyOf: ["usageDescription", "description"])
            }
        }

        guard let entries = try? container.decode([Failable<NamedPrivacy>].self,
                                                   forKey: "privacy") else { return [:] }
        var result: [String: String] = [:]
        for entry in entries.compacted() {
            result[entry.name] = entry.usageDescription ?? ""
        }
        return result
    }

    private static func decodeEntitlements(_ container: KeyedDecodingContainer<AnyKey>) -> [String] {
        // Usually plain strings.
        let plain = container.stringArray("entitlements")
        if !plain.isEmpty { return plain }

        // Occasionally objects with a `name` field.
        struct NamedEntitlement: Decodable { let name: String }
        if let objects = try? container.decode([Failable<NamedEntitlement>].self,
                                                forKey: "entitlements") {
            return objects.compacted().map(\.name)
        }
        return []
    }

    /// AltStore 1.x listed privacy strings as `permissions: [{type, usageDescription}]`.
    static func legacy(from container: KeyedDecodingContainer<AnyKey>) -> AltAppPermissions? {
        struct LegacyPermission: Decodable {
            let type: String
            let usageDescription: String?
        }
        guard let entries = try? container.decode([Failable<LegacyPermission>].self,
                                                   forKey: "permissions") else { return nil }

        let items = entries.compacted()
        guard !items.isEmpty else { return nil }

        var permissions = AltAppPermissions()
        for item in items {
            permissions.privacy[item.type] = item.usageDescription ?? ""
        }
        return permissions
    }
}

// MARK: - Version

extension AltAppVersion {

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)

        // A version with no download is unusable; drop it rather than showing
        // an install button that cannot work.
        guard let download = container.url(anyOf: ["downloadURL", "url"]) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath,
                      debugDescription: "Version has no downloadURL"))
        }

        downloadURL = download
        version = container.string(anyOf: ["version", "absoluteVersion"]) ?? "1.0"
        buildVersion = container.string("buildVersion")
        marketingVersion = container.string("marketingVersion")
        date = container.date(anyOf: ["date", "versionDate"])
        localizedDescription = container.string(anyOf: ["localizedDescription",
                                                        "versionDescription"])
        size = container.int64("size") ?? 0
        minOSVersion = container.string("minOSVersion")
        maxOSVersion = container.string("maxOSVersion")
        sha256 = container.string("sha256")
    }
}

// MARK: - App

extension AltApp {

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)

        // Bundle ID is the app's identity across sources - without it there is
        // nothing to dedupe on and nothing to sign against.
        guard let identifier = container.string(anyOf: ["bundleIdentifier", "appID"]) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath,
                      debugDescription: "App has no bundleIdentifier"))
        }

        bundleIdentifier = identifier
        name = container.string("name") ?? identifier
        developerName = container.string("developerName")
        subtitle = container.string("subtitle")
        localizedDescription = container.string("localizedDescription")
        iconURL = container.url("iconURL")
        tintColor = container.string("tintColor")
        category = container.string("category")
        // `contains` only reports whether the key exists, so `"patreon":
        // null`, `"patreon": false` and `"patreon": {}` all marked an app as
        // gated on a repository that emits the key unconditionally. `bool(_:)`
        // decodes the value and treats only a genuinely truthy one as gating.
        isPatreonGated = container.bool("patreon") ?? false

        screenshots = Self.decodeScreenshots(container)
        permissions = Self.decodePermissions(container)
        versions = Self.decodeVersions(container, decoder: decoder)
    }

    // MARK: Pieces

    private static func decodeScreenshots(
        _ container: KeyedDecodingContainer<AnyKey>
    ) -> ScreenshotSet {
        if let set = try? container.decode(ScreenshotSet.self, forKey: "screenshots"),
           !set.isEmpty {
            return set
        }
        // Older sources use screenshotURLs: [String].
        let legacy = container.stringArray("screenshotURLs")
            .compactMap(URL.init(string:))
            .map { Screenshot(url: $0, width: nil, height: nil) }

        var set = ScreenshotSet()
        set.iphone = legacy
        return set
    }

    private static func decodePermissions(
        _ container: KeyedDecodingContainer<AnyKey>
    ) -> AltAppPermissions {
        if let modern = try? container.decode(AltAppPermissions.self, forKey: "appPermissions"),
           !modern.isEmpty {
            return modern
        }
        return AltAppPermissions.legacy(from: container) ?? AltAppPermissions()
    }

    /// `versions` when present, otherwise one synthesized from the flat
    /// pre-1.6 fields. Many sources carry both, duplicating the same release -
    /// the array wins.
    private static func decodeVersions(
        _ container: KeyedDecodingContainer<AnyKey>,
        decoder: Decoder
    ) -> [AltAppVersion] {
        if let entries = try? container.decode([Failable<AltAppVersion>].self,
                                                forKey: "versions") {
            let versions = entries.compacted()
            if !versions.isEmpty { return versions }
        }

        // Flat form: the app object itself describes a single version.
        if let flat = try? AltAppVersion(from: decoder) {
            return [flat]
        }
        return []
    }
}

// MARK: - Source

extension AltSource {

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)

        name = container.string("name") ?? "Untitled Source"
        identifier = container.string("identifier")
        subtitle = container.string("subtitle")
        localizedDescription = container.string(anyOf: ["description", "localizedDescription"])
        iconURL = container.url("iconURL")
        headerURL = container.url("headerURL")
        website = container.url("website")
        tintColor = container.string("tintColor")
        isNSFW = container.bool("nsfw") ?? false
        featuredAppIDs = container.stringArray("featuredApps")
        patreonURL = container.url("patreonURL")

        if let entries = try? container.decode([Failable<AltApp>].self, forKey: "apps") {
            apps = entries.compacted()
        }
        if let entries = try? container.decode([Failable<AltNewsItem>].self, forKey: "news") {
            news = entries.compacted()
        }
    }
}

// MARK: - News

extension AltNewsItem {

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)

        guard let id = container.string("identifier") else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath,
                      debugDescription: "News item has no identifier"))
        }

        identifier = id
        title = container.string("title") ?? ""
        caption = container.string("caption")
        date = container.date("date")
        tintColor = container.string("tintColor")
        imageURL = container.url("imageURL")
        url = container.url("url")
        appID = container.string("appID")
    }
}
