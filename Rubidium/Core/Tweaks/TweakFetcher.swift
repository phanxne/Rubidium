//
//  TweakFetcher.swift
//  Rubidium
//
//  Resolves a TweakDefinition (a GitHub repo + an asset-name pattern) to a
//  concrete downloaded file, cached on disk by the release asset's identity so
//  re-installing the same tweak build costs nothing.
//
//  The file it produces is a local .dylib or .deb; importing it into the
//  on-device tweak library is TweakStore's job, kept separate so this actor
//  never touches the main-actor store.
//

import Foundation

enum TweakFetchError: LocalizedError {
    case httpStatus(Int)
    case noRelease
    case noMatchingAsset(pattern: String)
    case invalidPattern(String)
    case emptyDownload
    case invalidCatalogValue(field: String, value: String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return "GitHub returned HTTP \(code) while resolving the tweak."
        case .noRelease:
            return "That tweak's repository has no published release."
        case .noMatchingAsset(let pattern):
            return "No release asset matched \(pattern). The tweak may have been renamed."
        case .invalidPattern(let pattern):
            return "The catalog's asset pattern is invalid: \(pattern)."
        case .emptyDownload:
            return "The tweak asset downloaded as an empty file."
        case .invalidCatalogValue(let field, let value):
            return "The catalog's \(field) is invalid: \(value)."
        }
    }
}

/// A downloaded, cached tweak asset ready to be imported.
struct FetchedTweakAsset {
    let definitionID: String
    /// Local file: a .dylib or .deb.
    let fileURL: URL
    let assetName: String
    /// GitHub asset id - unique per uploaded file, used as the reuse key.
    let assetID: Int
    let releaseTag: String
}

actor TweakFetcher {

    static let shared = TweakFetcher()

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 60
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: GitHub wire format (only the fields we use)

    private struct Release: Decodable {
        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    struct Asset: Decodable, Equatable {
        let name: String
        let downloadURL: URL
        let id: Int
        let size: Int

        enum CodingKeys: String, CodingKey {
            case name
            case downloadURL = "browser_download_url"
            case id
            case size
        }
    }

    // MARK: Fetch

    /// Resolves the latest release, picks the matching asset, and returns it -
    /// from the on-disk cache when the same asset id was fetched before.
    func fetch(_ definition: TweakDefinition) async throws -> FetchedTweakAsset {
        // Both values come from the unsigned remote catalog: the id becomes a
        // cache file name and the repo becomes a URL path, so reject anything
        // that could escape either.
        guard Self.isValidDefinitionID(definition.id) else {
            throw TweakFetchError.invalidCatalogValue(field: "tweak id", value: definition.id)
        }
        guard Self.isValidRepo(definition.repo) else {
            throw TweakFetchError.invalidCatalogValue(field: "repository", value: definition.repo)
        }
        let release = try await latestRelease(repo: definition.repo)
        let asset = try Self.selectAsset(from: release.assets, pattern: definition.assetPattern)

        let cached = cacheURL(definitionID: definition.id, asset: asset)
        if FileManager.default.fileExists(atPath: cached.path) {
            return FetchedTweakAsset(definitionID: definition.id,
                                     fileURL: cached,
                                     assetName: asset.name,
                                     assetID: asset.id,
                                     releaseTag: release.tagName)
        }

        let data = try await download(asset.downloadURL)
        guard !data.isEmpty else { throw TweakFetchError.emptyDownload }
        try data.write(to: cached, options: .atomic)

        return FetchedTweakAsset(definitionID: definition.id,
                                 fileURL: cached,
                                 assetName: asset.name,
                                 assetID: asset.id,
                                 releaseTag: release.tagName)
    }

    // MARK: Catalog value validation (pure, unit-tested)

    private static func matches(_ value: String, pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    /// A single safe file-name component: no separators, no "." or "..".
    static func isValidDefinitionID(_ id: String) -> Bool {
        matches(id, pattern: "^[A-Za-z0-9._-]+$") && id != "." && id != ".."
    }

    /// "owner/name" with GitHub's allowed characters and no dot-only segments.
    static func isValidRepo(_ repo: String) -> Bool {
        guard matches(repo, pattern: "^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$") else { return false }
        return !repo.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    // MARK: Asset selection (pure, unit-tested)

    /// First asset whose name matches the pattern. Case-insensitive; anchored
    /// by the pattern itself, so a catalog author controls exactness.
    static func selectAsset(from assets: [Asset], pattern: String) throws -> Asset {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.caseInsensitive]) else {
            throw TweakFetchError.invalidPattern(pattern)
        }
        for asset in assets {
            let range = NSRange(asset.name.startIndex..., in: asset.name)
            if regex.firstMatch(in: asset.name, range: range) != nil {
                return asset
            }
        }
        throw TweakFetchError.noMatchingAsset(pattern: pattern)
    }

    // MARK: Networking

    private func latestRelease(repo: String) async throws -> Release {
        guard Self.isValidRepo(repo),
              let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw TweakFetchError.invalidCatalogValue(field: "repository", value: repo)
        }
        var request = URLRequest(url: url)
        request.setValue("Rubidium", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TweakFetchError.noRelease }
        if http.statusCode == 404 { throw TweakFetchError.noRelease }
        guard (200..<300).contains(http.statusCode) else {
            throw TweakFetchError.httpStatus(http.statusCode)
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    private func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Rubidium", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw TweakFetchError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: Cache

    /// Keyed by the GitHub asset id, which is unique per uploaded file, so a new
    /// release upload gets a fresh cache slot and a re-run reuses the old one.
    private func cacheURL(definitionID: String, asset: Asset) -> URL {
        let ext = (asset.name as NSString).pathExtension.lowercased()
        let safeExt = (ext == "dylib" || ext == "deb") ? ext : "bin"
        let name = "\(definitionID)-\(asset.id).\(safeExt)"
        return Paths.tweakAssets.appendingPathComponent(name)
    }
}
