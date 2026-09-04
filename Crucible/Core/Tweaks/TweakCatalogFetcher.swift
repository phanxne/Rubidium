//
//  TweakCatalogFetcher.swift
//  Crucible
//
//  Downloads and decodes the hosted tweak catalog, using ETag / Last-Modified
//  so an unchanged catalog costs one round trip and no parsing. Mirrors
//  SourceFetcher; kept separate because the payload and errors differ.
//

import Foundation

enum TweakCatalogFetchError: LocalizedError {
    case httpStatus(Int)
    case notJSON(contentType: String?)
    case emptyResponse
    case decodingFailed(underlying: Error)
    case schemaTooNew(found: Int, supported: Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return "The tweak catalog server returned HTTP \(code)."
        case .notJSON(let contentType):
            return "The catalog URL returned \(contentType ?? "a non-JSON response"). "
                 + "It must point at the raw catalog.json."
        case .emptyResponse:
            return "The catalog server returned an empty response."
        case .decodingFailed(let underlying):
            return "The tweak catalog could not be read: \(underlying.localizedDescription)"
        case .schemaTooNew(let found, let supported):
            return "This catalog needs a newer Crucible (format v\(found), "
                 + "this build reads up to v\(supported)). Update the app."
        }
    }
}

struct FetchedTweakCatalog {
    let catalog: TweakCatalog
    let etag: String?
    let lastModified: String?
    /// false when the server answered 304 and the cached copy is still current.
    let isModified: Bool
}

actor TweakCatalogFetcher {

    static let shared = TweakCatalogFetcher()

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.httpAdditionalHeaders = ["Accept": "application/json"]
            self.session = URLSession(configuration: configuration)
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func fetch(url: URL,
               etag: String? = nil,
               lastModified: String? = nil) async throws -> FetchedTweakCatalog {

        var request = URLRequest(url: url)
        request.setValue("Crucible", forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TweakCatalogFetchError.emptyResponse
        }

        if http.statusCode == 304 {
            return FetchedTweakCatalog(
                catalog: TweakCatalog(schemaVersion: TweakCatalog.supportedSchemaVersion,
                                      updatedAt: nil,
                                      entries: []),
                etag: etag,
                lastModified: lastModified,
                isModified: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw TweakCatalogFetchError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else { throw TweakCatalogFetchError.emptyResponse }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased()
        if let contentType, contentType.contains("text/html") {
            throw TweakCatalogFetchError.notJSON(contentType: "an HTML page")
        }

        let catalog: TweakCatalog
        do {
            catalog = try Self.makeDecoder().decode(TweakCatalog.self, from: data)
        } catch {
            throw TweakCatalogFetchError.decodingFailed(underlying: error)
        }

        guard catalog.schemaVersion <= TweakCatalog.supportedSchemaVersion else {
            throw TweakCatalogFetchError.schemaTooNew(
                found: catalog.schemaVersion,
                supported: TweakCatalog.supportedSchemaVersion)
        }

        return FetchedTweakCatalog(
            catalog: catalog,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
            isModified: true)
    }
}
