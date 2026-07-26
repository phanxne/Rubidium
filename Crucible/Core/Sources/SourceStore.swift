//
//  SourceStore.swift
//  Crucible
//
//  Owns added repositories: persistence, refresh, and the aggregated app list.
//

import Combine
import CoreData
import Foundation

// MARK: - View models

struct StoredSource: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let subtitle: String?
    let localizedDescription: String?
    let iconURL: URL?
    let headerURL: URL?
    let website: URL?
    let tintColor: String?
    let isNSFW: Bool
    let lastRefreshed: Date?
    let appCount: Int
    let featuredAppIDs: [String]
}

/// An app together with the repository it came from.
struct BrowseApp: Identifiable, Equatable {
    let app: AltApp
    let sourceID: UUID
    let sourceName: String

    var id: String { "\(sourceID.uuidString)-\(app.bundleIdentifier)" }

    static func == (lhs: BrowseApp, rhs: BrowseApp) -> Bool { lhs.id == rhs.id }
}

enum SourceStoreError: LocalizedError {
    case duplicate(name: String)

    var errorDescription: String? {
        switch self {
        case .duplicate(let name):
            return "That repository is already added as \"\(name)\"."
        }
    }
}

// MARK: - Store

@MainActor
final class SourceStore: ObservableObject {

    /// Repositories are re-fetched at most this often unless explicitly refreshed.
    static let refreshInterval: TimeInterval = 60 * 60

    @Published private(set) var sources: [StoredSource] = []
    @Published private(set) var apps: [BrowseApp] = []
    @Published private(set) var refreshingSourceIDs: Set<UUID> = []
    @Published var lastError: String?

    private let stack: CoreDataStack
    private let fetcher: SourceFetcher

    init(stack: CoreDataStack = .shared, fetcher: SourceFetcher = .shared) {
        self.stack = stack
        self.fetcher = fetcher
        reload()
    }

    var isRefreshing: Bool { !refreshingSourceIDs.isEmpty }

    // MARK: Reading

    func reload() {
        let request = CDSource.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "sortIndex", ascending: true)]

        let rows = (try? stack.viewContext.fetch(request)) ?? []

        sources = rows.compactMap { row in
            guard let url = URL(string: row.url) else { return nil }
            return StoredSource(id: row.id,
                                url: url,
                                name: row.name ?? url.host ?? "Repository",
                                subtitle: row.subtitle,
                                localizedDescription: row.summary,
                                iconURL: row.iconURL.flatMap(URL.init(string:)),
                                headerURL: row.headerURL.flatMap(URL.init(string:)),
                                website: row.website.flatMap(URL.init(string:)),
                                tintColor: row.tintColor,
                                isNSFW: row.isNSFW,
                                lastRefreshed: row.lastRefreshed,
                                appCount: (row.apps as? Set<CDStoreApp>)?.count ?? 0,
                                featuredAppIDs: Self.decodeStrings(row.featuredJSON))
        }

        apps = rows.flatMap { row -> [BrowseApp] in
            let name = row.name ?? row.url
            let stored = (row.apps as? Set<CDStoreApp>) ?? []
            return stored
                .map { BrowseApp(app: Self.makeApp($0), sourceID: row.id, sourceName: name) }
                .sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
        }
    }

    func apps(inSource id: UUID) -> [BrowseApp] {
        apps.filter { $0.sourceID == id }
    }

    func source(id: UUID) -> StoredSource? {
        sources.first { $0.id == id }
    }

    /// Every app across every repository, deduped by bundle identifier keeping
    /// the newest release. Two repos carrying the same app is common; showing
    /// it twice is not useful.
    func aggregatedApps(searchText: String = "",
                        compatibleOnly: Bool = false) -> [BrowseApp] {
        var newest: [String: BrowseApp] = [:]

        for candidate in apps {
            let key = candidate.app.bundleIdentifier
            guard let existing = newest[key] else {
                newest[key] = candidate
                continue
            }
            if Self.isNewer(candidate, than: existing) {
                newest[key] = candidate
            }
        }

        var results = Array(newest.values)

        if compatibleOnly {
            results = results.filter {
                $0.app.latestCompatibleVersion?.isCompatibleWithCurrentDevice ?? false
            }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            results = results.filter { Self.matches($0, query: query) }
        }

        return results.sorted {
            $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
    }

    private static func isNewer(_ lhs: BrowseApp, than rhs: BrowseApp) -> Bool {
        let left = lhs.app.latestVersion
        let right = rhs.app.latestVersion

        // Prefer a real date when both have one.
        if let leftDate = left?.date, let rightDate = right?.date {
            return leftDate > rightDate
        }
        // A dated release beats an undated one.
        if left?.date != nil { return true }
        if right?.date != nil { return false }
        // Otherwise fall back to version string ordering.
        return (left?.version ?? "").compare(right?.version ?? "", options: .numeric)
            == .orderedDescending
    }

    private static func matches(_ candidate: BrowseApp, query: String) -> Bool {
        let fields = [candidate.app.name,
                      candidate.app.bundleIdentifier,
                      candidate.app.developerName ?? "",
                      candidate.app.subtitle ?? "",
                      candidate.sourceName]
        return fields.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    // MARK: Adding

    /// Adds a repository, fetching it before anything is persisted so a bad URL
    /// leaves no half-added entry behind.
    func add(urlString: String) async throws {
        guard let url = SourceFetcher.normalize(urlString) else {
            throw SourceFetchError.invalidURL
        }

        if let existing = sources.first(where: { $0.url == url }) {
            throw SourceStoreError.duplicate(name: existing.name)
        }

        let fetched = try await fetcher.fetch(url: url)

        let id = UUID()
        let context = stack.viewContext
        let row = CDSource(context: context)
        row.id = id
        row.url = url.absoluteString
        row.sortIndex = Int32(sources.count)

        apply(fetched, to: row, in: context)
        stack.saveViewContext()
        reload()
    }

    // MARK: Refreshing

    /// Refreshes one repository. `force` bypasses the TTL.
    func refresh(_ source: StoredSource, force: Bool = false) async {
        if !force,
           let last = source.lastRefreshed,
           Date().timeIntervalSince(last) < Self.refreshInterval {
            return
        }

        refreshingSourceIDs.insert(source.id)
        defer { refreshingSourceIDs.remove(source.id) }

        let request = CDSource.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", source.id as CVarArg)
        guard let row = try? stack.viewContext.fetch(request).first else { return }

        do {
            let fetched = try await fetcher.fetch(url: source.url,
                                                  etag: row.etag,
                                                  lastModified: row.lastModified)

            if fetched.isModified {
                apply(fetched, to: row, in: stack.viewContext)
            } else {
                // 304: contents are still current, just record the check.
                row.lastRefreshed = Date()
            }
            stack.saveViewContext()
            reload()
        } catch {
            lastError = "\(source.name): \(error.localizedDescription)"
        }
    }

    func refreshAll(force: Bool = false) async {
        for source in sources {
            await refresh(source, force: force)
        }
    }

    // MARK: Deleting

    func delete(_ source: StoredSource) {
        let request = CDSource.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", source.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            // Apps and news cascade from the relationship delete rules.
            stack.viewContext.delete(row)
        }
        stack.saveViewContext()
        reload()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        var ordered = sources
        ordered.move(fromOffsets: offsets, toOffset: destination)

        let request = CDSource.fetchRequest()
        let rows = (try? stack.viewContext.fetch(request)) ?? []
        for (index, item) in ordered.enumerated() {
            rows.first { $0.id == item.id }?.sortIndex = Int32(index)
        }
        stack.saveViewContext()
        reload()
    }

    // MARK: Persistence mapping

    private func apply(_ fetched: FetchedSource,
                       to row: CDSource,
                       in context: NSManagedObjectContext) {
        let source = fetched.source

        row.name = source.name
        row.identifier = source.identifier
        row.subtitle = source.subtitle
        row.summary = source.localizedDescription
        row.iconURL = source.iconURL?.absoluteString
        row.headerURL = source.headerURL?.absoluteString
        row.website = source.website?.absoluteString
        row.tintColor = source.tintColor
        row.isNSFW = source.isNSFW
        row.lastRefreshed = Date()
        row.etag = fetched.etag
        row.lastModified = fetched.lastModified
        row.featuredJSON = Self.encodeStrings(source.featuredAppIDs)

        // Replace wholesale rather than diffing. A repository is a full
        // snapshot, and apps do get removed from them.
        for existing in (row.apps as? Set<CDStoreApp>) ?? [] {
            context.delete(existing)
        }
        for existing in (row.news as? Set<CDNewsItem>) ?? [] {
            context.delete(existing)
        }

        for app in source.apps {
            let appRow = CDStoreApp(context: context)
            appRow.id = UUID()
            appRow.bundleIdentifier = app.bundleIdentifier
            appRow.name = app.name
            appRow.developerName = app.developerName
            appRow.subtitle = app.subtitle
            appRow.localizedDescription = app.localizedDescription
            appRow.iconURL = app.iconURL?.absoluteString
            appRow.tintColor = app.tintColor
            appRow.category = app.category
            appRow.screenshotsJSON = Self.encode(app.screenshots)
            appRow.permissionsJSON = Self.encode(app.permissions)
            appRow.isPatreonGated = app.isPatreonGated
            appRow.source = row

            for (index, version) in app.versions.enumerated() {
                let versionRow = CDAppVersion(context: context)
                versionRow.id = UUID()
                versionRow.version = version.version
                versionRow.buildVersion = version.buildVersion
                versionRow.marketingVersion = version.marketingVersion
                versionRow.date = version.date
                versionRow.localizedDescription = version.localizedDescription
                versionRow.downloadURL = version.downloadURL.absoluteString
                versionRow.size = version.size
                versionRow.minOSVersion = version.minOSVersion
                versionRow.maxOSVersion = version.maxOSVersion
                // Preserves source order, which determines "latest".
                versionRow.sortIndex = Int32(index)
                versionRow.app = appRow
            }
        }

        for item in source.news {
            let newsRow = CDNewsItem(context: context)
            newsRow.id = UUID()
            newsRow.identifier = item.identifier
            newsRow.title = item.title
            newsRow.caption = item.caption
            newsRow.date = item.date
            newsRow.tintColor = item.tintColor
            newsRow.imageURL = item.imageURL?.absoluteString
            newsRow.url = item.url?.absoluteString
            newsRow.appID = item.appID
            newsRow.source = row
        }
    }

    private static func makeApp(_ row: CDStoreApp) -> AltApp {
        var app = AltApp(name: row.name, bundleIdentifier: row.bundleIdentifier)
        app.developerName = row.developerName
        app.subtitle = row.subtitle
        app.localizedDescription = row.localizedDescription
        app.iconURL = row.iconURL.flatMap(URL.init(string:))
        app.tintColor = row.tintColor
        app.category = row.category
        app.isPatreonGated = row.isPatreonGated
        app.screenshots = decode(ScreenshotSet.self, from: row.screenshotsJSON) ?? ScreenshotSet()
        app.permissions = decode(AltAppPermissions.self, from: row.permissionsJSON)
            ?? AltAppPermissions()

        let versions = (row.versions as? Set<CDAppVersion>) ?? []
        app.versions = versions
            .sorted { $0.sortIndex < $1.sortIndex }
            .compactMap { versionRow in
                guard let url = URL(string: versionRow.downloadURL) else { return nil }
                return AltAppVersion(version: versionRow.version,
                                     buildVersion: versionRow.buildVersion,
                                     marketingVersion: versionRow.marketingVersion,
                                     date: versionRow.date,
                                     localizedDescription: versionRow.localizedDescription,
                                     downloadURL: url,
                                     size: versionRow.size,
                                     minOSVersion: versionRow.minOSVersion,
                                     maxOSVersion: versionRow.maxOSVersion,
                                     sha256: nil)
            }
        return app
    }

    // MARK: JSON helpers

    private static func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeStrings(_ values: [String]) -> String? {
        encode(values)
    }

    private static func decodeStrings(_ json: String?) -> [String] {
        decode([String].self, from: json) ?? []
    }
}
