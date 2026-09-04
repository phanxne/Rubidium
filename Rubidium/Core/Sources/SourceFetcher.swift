//
//  SourceFetcher.swift
//  Rubidium
//
//  Downloads and decodes a repository JSON.
//

import Foundation

enum SourceFetchError: LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case notJSON(contentType: String?)
    case emptyResponse
    case decodingFailed(underlying: Error)
    case noApps

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "That is not a valid URL."
        case .httpStatus(let code):
            switch code {
            case 404: return "The server returned 404. Check the URL - repository files are often named apps.json or source.json."
            case 403: return "The server refused the request (403). The repository may be private or geo-restricted."
            default:  return "The server returned HTTP \(code)."
            }
        case .notJSON(let contentType):
            return "That URL returned \(contentType ?? "a non-JSON response"). "
                 + "Make sure you are using the raw JSON link, not a web page."
        case .emptyResponse:
            return "The server returned an empty response."
        case .decodingFailed(let underlying):
            return "The repository JSON could not be read: \(underlying.localizedDescription)"
        case .noApps:
            return "That repository parsed correctly but contains no usable apps."
        }
    }
}

struct FetchedSource {
    let source: AltSource
    let etag: String?
    let lastModified: String?
    /// nil when the server answered 304 and the cached copy is still current.
    let isModified: Bool
}

actor SourceFetcher {

    static let shared = SourceFetcher()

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

    /// Fetches and decodes a source.
    ///
    /// `etag`/`lastModified` from a previous fetch enable a conditional request,
    /// so an unchanged repository costs one round trip and no parsing.
    func fetch(url: URL,
               etag: String? = nil,
               lastModified: String? = nil) async throws -> FetchedSource {

        var request = URLRequest(url: url)
        request.setValue("Rubidium", forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SourceFetchError.emptyResponse
        }

        if http.statusCode == 304 {
            // Caller keeps what it has.
            return FetchedSource(source: AltSource(name: ""),
                                 etag: etag,
                                 lastModified: lastModified,
                                 isModified: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw SourceFetchError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else { throw SourceFetchError.emptyResponse }

        // A URL that returns HTML is nearly always a GitHub blob page rather
        // than the raw file - worth saying so plainly.
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased()
        if let contentType, contentType.contains("text/html") {
            throw SourceFetchError.notJSON(contentType: "an HTML page")
        }

        let source: AltSource
        do {
            source = try JSONDecoder().decode(AltSource.self, from: data)
        } catch {
            throw SourceFetchError.decodingFailed(underlying: error)
        }

        guard !source.apps.isEmpty else { throw SourceFetchError.noApps }

        return FetchedSource(source: source,
                             etag: http.value(forHTTPHeaderField: "ETag"),
                             lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                             isModified: true)
    }

    /// Normalises what the user typed into a fetchable URL.
    nonisolated static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // altstore:// and sidestore:// deep links wrap the real URL.
        for scheme in ["altstore://source?url=", "sidestore://source?url="] {
            if text.lowercased().hasPrefix(scheme) {
                text = String(text.dropFirst(scheme.count))
                    .removingPercentEncoding ?? text
            }
        }

        if !text.contains("://") { text = "https://" + text }

        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }
}
