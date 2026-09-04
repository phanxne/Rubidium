//
//  AppCategoryLookup.swift
//  Crucible
//
//  Resolves a bundle identifier against Apple's free, unauthenticated iTunes
//  Lookup API. Most apps in a repo are tweaked builds of something that
//  really shipped on the App Store under the same bundle ID, so this is real
//  Apple-assigned data - rating, real developer, description, screenshots,
//  age rating, category - not a guess. It just doesn't cover apps that never
//  had a public App Store listing.
//
//  Apple doesn't publish a hard rate limit for this endpoint; ~20 req/min is
//  the commonly observed safe ceiling before 403s start. This actor enforces
//  that itself rather than finding out the hard way against a 15,000-app repo.
//

import Foundation

/// The subset of an iTunes Lookup entry Crucible has a use for - App
/// Store-sourced data an AltStore-style repo JSON typically doesn't carry
/// (or carries unreliably): real rating, real developer, age rating,
/// higher-res artwork, and the App Store's own screenshots/description.
struct AppStoreMetadata: Codable, Equatable {
    /// The app's real App Store name. Repo listings routinely carry a working
    /// title instead - "SoundCloud (GS)", "IGRocketRegram_1.0-b7_338.0.0" -
    /// which is useful for telling two mods apart and useless for browsing.
    var trackName: String?
    var primaryGenreName: String
    var genres: [String]
    var averageUserRating: Double?
    var userRatingCount: Int?
    var artistName: String?
    var sellerName: String?
    var storeDescription: String?
    var releaseNotes: String?
    var screenshotURLs: [URL]
    var artworkURL512: URL?
    var contentAdvisoryRating: String?
    var advisories: [String]
    var version: String?
    var currentVersionReleaseDate: Date?
    var fileSizeBytes: Int64?
    var trackViewURL: URL?
    var minimumOSVersion: String?
    var trackId: Int?
    var artistViewURL: URL?
    var primaryGenreId: Int?
}

/// One review from the App Store's public, unauthenticated RSS feed - real
/// author, star rating, title, and body, not Crucible's invention.
struct AppStoreReview: Codable, Equatable, Identifiable {
    var id: String
    var author: String
    var rating: Int
    var title: String
    var body: String
    var date: Date?
}

actor AppCategoryLookup {

    static let shared = AppCategoryLookup()

    private let session: URLSession
    private let minimumRequestSpacing: TimeInterval = 3.1 // ~19/min, a hair under the ceiling

    /// The earliest instant the next request may go out.
    ///
    /// A reservation rather than a record of the last request, because `await`
    /// is a suspension point even on an actor: every task queued behind the
    /// first one enters `waitForSlot` while that first one is still sleeping,
    /// before any of them has written a timestamp back. Reading "when did the
    /// last request happen" and sleeping off the difference therefore has all
    /// of them read the same value, compute the same delay, and wake together
    /// - which turns 200 lookups into one simultaneous burst a few seconds
    /// late, and Apple answers a burst like that with 403s. Claiming the slot
    /// before suspending is what makes the spacing real.
    private var nextSlot: Date?

    init(session: URLSession = .shared) {
        self.session = session
    }

    private struct LookupResult: Decodable {
        let results: [Entry]

        struct Entry: Decodable {
            /// Only needed by the batched lookup, which gets one flat array
            /// back for many identifiers and has no other way to tell whose
            /// entry is whose. Apple omits entries it has no listing for
            /// rather than returning a placeholder, so the response is not
            /// positionally aligned with the request.
            let bundleId: String?
            let trackName: String?
            let primaryGenreName: String?
            let genres: [String]?
            let averageUserRating: Double?
            let userRatingCount: Int?
            let artistName: String?
            let sellerName: String?
            let description: String?
            let releaseNotes: String?
            let screenshotUrls: [String]?
            let artworkUrl512: String?
            let contentAdvisoryRating: String?
            let advisories: [String]?
            let version: String?
            let currentVersionReleaseDate: String?
            let fileSizeBytes: String?
            let trackViewUrl: String?
            let minimumOsVersion: String?
            let trackId: Int?
            let artistViewUrl: String?
            let primaryGenreId: Int?
        }
    }

    // MARK: - Chart position

    private struct ChartFeed: Decodable {
        let feed: Feed
        struct Feed: Decodable {
            let entry: [Entry]?
        }
        struct Entry: Decodable {
            let id: Identifier?
            struct Identifier: Decodable {
                let attributes: Attributes?
                struct Attributes: Decodable {
                    let imBundleId: String?
                    enum CodingKeys: String, CodingKey {
                        case imBundleId = "im:bundleId"
                    }
                }
            }
        }
    }

    /// The App Store's public top-free chart for one genre, as
    /// bundleIdentifier -> 1-based position. Only apps that actually place in
    /// the top `limit` appear, which for a sideload repo is a small minority -
    /// the caller is expected to show nothing rather than invent a position.
    func chartPositions(genreId: Int, limit: Int = 200,
                        country: String = "us") async throws -> [String: Int] {
        await waitForSlot()

        let url = URL(string: "https://itunes.apple.com/\(country)/rss/topfreeapplications/limit=\(limit)/genre=\(genreId)/json")!
        let (data, response) = try await session.data(from: url)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LookupError.httpError(http.statusCode)
        }

        let decoded = try JSONDecoder().decode(ChartFeed.self, from: data)
        var positions: [String: Int] = [:]
        for (index, entry) in (decoded.feed.entry ?? []).enumerated() {
            guard let bundleId = entry.id?.attributes?.imBundleId else { continue }
            positions[bundleId] = index + 1
        }
        return positions
    }

    // MARK: - Reviews

    private struct ReviewFeed: Decodable {
        let feed: Feed
        struct Feed: Decodable {
            let entry: [Entry]?
        }
        struct Entry: Decodable {
            let author: Author?
            let rating: TextValue?
            let title: TextValue?
            let content: TextValue?
            let updated: TextValue?
            let id: TextValue?

            enum CodingKeys: String, CodingKey {
                case author, title, content, updated, id
                case rating = "im:rating"
            }
        }
        struct Author: Decodable {
            let name: TextValue?
        }
        struct TextValue: Decodable {
            let label: String
        }
    }

    private static let reviewDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// The App Store's public reviews RSS, as JSON. The feed's first entry is
    /// the app summary, not a review, so it's dropped. Undocumented but
    /// stable and widely relied on; no auth, same host as lookup.
    func reviews(forTrackId trackId: Int, country: String = "us") async throws -> [AppStoreReview] {
        await waitForSlot()

        let url = URL(string: "https://itunes.apple.com/\(country)/rss/customerreviews/id=\(trackId)/sortBy=mostRecent/json")!
        let (data, response) = try await session.data(from: url)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LookupError.httpError(http.statusCode)
        }

        let decoded = try JSONDecoder().decode(ReviewFeed.self, from: data)
        let entries = (decoded.feed.entry ?? []).dropFirst() // first entry is the app itself

        return entries.compactMap { entry -> AppStoreReview? in
            guard let author = entry.author?.name?.label,
                  let ratingText = entry.rating?.label, let rating = Int(ratingText),
                  let title = entry.title?.label,
                  let body = entry.content?.label,
                  let id = entry.id?.label
            else { return nil }

            var date: Date?
            if let updatedLabel = entry.updated?.label {
                date = Self.reviewDateFormatter.date(from: updatedLabel)
            }
            return AppStoreReview(id: id, author: author, rating: rating,
                                  title: title, body: body, date: date)
        }
    }

    enum LookupError: Error {
        case notFound
        case httpError(Int)
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Looks up one bundle identifier. Callers are expected to serialize
    /// their own concurrency (see AppCategoryStore) - this only guarantees
    /// requests it personally issues are spaced out, not that only one caller
    /// exists.
    func metadata(forBundleIdentifier bundleIdentifier: String) async throws -> AppStoreMetadata {
        await waitForSlot()

        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [URLQueryItem(name: "bundleId", value: bundleIdentifier)]

        let (data, response) = try await session.data(from: components.url!)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LookupError.httpError(http.statusCode)
        }

        let decoded = try JSONDecoder().decode(LookupResult.self, from: data)
        guard let entry = decoded.results.first,
              let metadata = Self.makeMetadata(from: entry) else {
            throw LookupError.notFound
        }
        return metadata
    }

    /// Looks up many bundle identifiers in one request.
    ///
    /// The endpoint accepts a comma-separated `bundleId` list, which is the
    /// difference between a catalogue that resolves and one that does not: the
    /// repositories this app is pointed at carry ~3,500 distinct identifiers,
    /// which one at a time is ~3,500 spaced requests - over thirteen hours -
    /// and in batches of 100 is 36 requests, under a minute. Sections keyed to
    /// App Store data (genre rails, ratings, charts) are empty shells until
    /// this has run.
    ///
    /// Apple omits identifiers it has no listing for rather than returning a
    /// placeholder, so the result is keyed by identifier and a missing key
    /// means the same thing `notFound` means from the single lookup: a real
    /// answer, not a failure.
    func metadata(forBundleIdentifiers identifiers: [String],
                  batchSize: Int = 100) async throws -> [String: AppStoreMetadata] {
        var resolved: [String: AppStoreMetadata] = [:]

        for start in stride(from: 0, to: identifiers.count, by: batchSize) {
            let chunk = Array(identifiers[start..<min(start + batchSize, identifiers.count)])
            guard !chunk.isEmpty else { continue }

            await waitForSlot()

            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [
                URLQueryItem(name: "bundleId", value: chunk.joined(separator: ",")),
                URLQueryItem(name: "limit", value: String(batchSize))
            ]

            var request = URLRequest(url: components.url!)
            // Apple answers a long lookup query with a 502 when it arrives
            // under a default library user agent; the same URL succeeds with a
            // browser one. Cheap to send and the difference between this
            // working and silently resolving nothing.
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw LookupError.httpError(http.statusCode)
            }

            let decoded = try JSONDecoder().decode(LookupResult.self, from: data)
            for entry in decoded.results {
                guard let identifier = entry.bundleId,
                      let metadata = Self.makeMetadata(from: entry) else { continue }
                resolved[identifier] = metadata
            }
        }

        return resolved
    }

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// nil when the entry carries no usable genre, which is what the single
    /// lookup reports as `notFound`.
    private static func makeMetadata(from entry: LookupResult.Entry) -> AppStoreMetadata? {
        guard let genre = entry.primaryGenreName, !genre.isEmpty else { return nil }

        var releaseDate: Date?
        if let raw = entry.currentVersionReleaseDate {
            releaseDate = dateFormatter.date(from: raw)
        }

        return AppStoreMetadata(
            trackName: entry.trackName,
            primaryGenreName: genre,
            genres: entry.genres ?? [genre],
            averageUserRating: entry.averageUserRating,
            userRatingCount: entry.userRatingCount,
            artistName: entry.artistName,
            sellerName: entry.sellerName,
            storeDescription: entry.description,
            releaseNotes: entry.releaseNotes,
            screenshotURLs: (entry.screenshotUrls ?? []).compactMap(URL.init(string:)),
            artworkURL512: entry.artworkUrl512.flatMap(URL.init(string:)),
            contentAdvisoryRating: entry.contentAdvisoryRating,
            advisories: entry.advisories ?? [],
            version: entry.version,
            currentVersionReleaseDate: releaseDate,
            fileSizeBytes: entry.fileSizeBytes.flatMap(Int64.init),
            trackViewURL: entry.trackViewUrl.flatMap(URL.init(string:)),
            minimumOSVersion: entry.minimumOsVersion,
            trackId: entry.trackId,
            artistViewURL: entry.artistViewUrl.flatMap(URL.init(string:)),
            primaryGenreId: entry.primaryGenreId)
    }

    private func waitForSlot() async {
        // Reserved and written back with no `await` in between, so the next
        // caller to enter sees this slot already taken and books the one
        // after it. See `nextSlot`.
        let now = Date()
        let slot = max(now, nextSlot ?? now)
        nextSlot = slot.addingTimeInterval(minimumRequestSpacing)

        let delay = slot.timeIntervalSince(now)
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}
