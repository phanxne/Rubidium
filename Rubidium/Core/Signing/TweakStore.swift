//
//  TweakStore.swift
//  Rubidium
//
//  The library of tweaks available for injection.
//
//  A `.deb` is unpacked at import time rather than at sign time, so the user
//  finds out immediately if it contains no dylib or uses a compression format
//  iOS cannot read - rather than sixty seconds into a signing run.
//
//  This is a plain JSON index over a directory, not Core Data: there are no
//  relationships to model and the files themselves are the source of truth.
//

import Combine
import Foundation

struct Tweak: Identifiable, Codable, Equatable, Sendable {

    enum Kind: String, Codable, Sendable {
        case dylib
        case deb
    }

    let id: UUID
    var name: String
    var kind: Kind
    /// Package identifier from the .deb control file, when there was one.
    var packageIdentifier: String?
    var version: String?
    /// Paths relative to this tweak's directory. A .deb often ships several.
    var dylibPaths: [String]
    var importedAt: Date
    var sizeInBytes: Int64
    /// Filter plists shipped alongside, recorded so the UI can explain that
    /// they do nothing here.
    var filterPlistNames: [String]

    /// Set when this tweak was imported from the hosted catalog rather than a
    /// user-picked file: the catalog tweak slug and the exact GitHub asset id
    /// it came from, so a re-install reuses it instead of piling up duplicates.
    /// Both nil for hand-imported tweaks. Optional so old index.json still
    /// decodes.
    var catalogTweakID: String? = nil
    var catalogAssetID: Int? = nil
    /// The GitHub repo the catalog asset came from. A catalog slug is only
    /// unique within one catalog entry, so two entries can share a slug while
    /// pointing at different repos; the repo keeps their builds apart.
    var catalogRepo: String? = nil

    var directory: URL {
        Paths.tweaks.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    var dylibURLs: [URL] {
        dylibPaths.map { directory.appendingPathComponent($0) }
    }

    var isPresent: Bool {
        !dylibURLs.isEmpty && dylibURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeInBytes, countStyle: .file)
    }

    /// True for a tweak that looks like ElleKit, so the substrate-swap option
    /// can find it without the user pointing at a file by hand.
    var looksLikeElleKit: Bool {
        let haystack = ([name, packageIdentifier ?? ""] + dylibPaths)
            .joined(separator: " ").lowercased()
        return haystack.contains("ellekit")
    }
}

enum TweakStoreError: LocalizedError {
    case unsupportedType(String)
    case alreadyImported(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedType(let ext):
            let named = ext.isEmpty ? "That file" : ".\(ext) files"
            return "\(named) cannot be injected. Import a .dylib or a .deb."
        case .alreadyImported(let name):
            return "\(name) is already in the tweak library."
        }
    }
}

@MainActor
final class TweakStore: ObservableObject {

    @Published private(set) var tweaks: [Tweak] = []

    private var indexURL: URL { Paths.tweaks.appendingPathComponent("index.json") }

    init() { reload() }

    // MARK: Reading

    func reload() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([Tweak].self, from: data) else {
            tweaks = []
            return
        }
        tweaks = decoded.sorted { $0.importedAt > $1.importedAt }
    }

    func tweak(id: UUID) -> Tweak? { tweaks.first { $0.id == id } }

    /// Every dylib for the given tweak IDs, in the order the IDs were given.
    func dylibs(for ids: [UUID]) -> [URL] {
        ids.compactMap { tweak(id: $0) }.flatMap(\.dylibURLs)
    }

    var elleKit: Tweak? { tweaks.first(where: \.looksLikeElleKit) }

    // MARK: Importing

    /// Copies and unpacks off the main actor: a large .deb takes seconds, and
    /// the interface has to stay responsive while it does.
    @discardableResult
    func importTweak(from url: URL) async throws -> Tweak {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let tweak = try await Task.detached(priority: .userInitiated) {
            try Self.unpack(from: url)
        }.value

        tweaks.insert(tweak, at: 0)
        persist()
        return tweak
    }

    /// Posted on the main actor when a catalog build replaces an older one, so
    /// stores that persist tweak IDs (signing defaults, per-app overrides,
    /// presets) can migrate the dead ID to the new one instead of leaving a
    /// reference that silently resolves to nothing at sign time. userInfo
    /// carries `oldIDKey` and `newIDKey`, both UUIDs.
    static let didReplaceTweakNotification = Notification.Name("TweakStoreDidReplaceTweak")
    static let oldIDKey = "oldID"
    static let newIDKey = "newID"

    /// Imports a tweak downloaded from the hosted catalog, tagging it with its
    /// origin so a later install of the same asset reuses it. If an entry for
    /// the same catalog tweak already exists, the old one (any build) is
    /// replaced so only the freshest asset for that slug is kept. A slug is
    /// only unique within a catalog entry, so when `repo` is given, only builds
    /// from that same repo count as the same tweak.
    @discardableResult
    func importCatalogAsset(from url: URL,
                            definitionID: String,
                            assetID: Int,
                            repo: String? = nil) async throws -> Tweak {
        // Same slug, and the same repo when both sides know it. Entries
        // imported before the repo was recorded match on the slug alone.
        func sameTweak(_ tweak: Tweak) -> Bool {
            guard tweak.catalogTweakID == definitionID else { return false }
            if let repo, let known = tweak.catalogRepo { return known == repo }
            return true
        }

        // Exact same asset already present: reuse as-is.
        if let existing = tweaks.first(where: {
            sameTweak($0) && $0.catalogAssetID == assetID && $0.isPresent
        }) {
            return existing
        }

        var imported = try await importTweak(from: url)
        imported.catalogTweakID = definitionID
        imported.catalogAssetID = assetID
        imported.catalogRepo = repo

        // Drop any older build of the same catalog tweak, then record the tags.
        let stale = tweaks.filter { sameTweak($0) && $0.id != imported.id }
        for old in stale { delete(old) }

        if let index = tweaks.firstIndex(where: { $0.id == imported.id }) {
            tweaks[index] = imported
        }
        persist()

        // Tell the option stores after the new entry is in place, so a
        // listener resolving the new ID finds it.
        for old in stale {
            NotificationCenter.default.post(name: Self.didReplaceTweakNotification,
                                            object: self,
                                            userInfo: [Self.oldIDKey: old.id,
                                                       Self.newIDKey: imported.id])
        }
        return imported
    }

    /// The file work of an import: everything but adding the result to the
    /// library.
    private nonisolated static func unpack(from url: URL) throws -> Tweak {
        let id = UUID()
        let directory = Paths.tweaks.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            switch url.pathExtension.lowercased() {
            case "dylib": return try importDylib(from: url, id: id, into: directory)
            case "deb":   return try importDeb(from: url, id: id, into: directory)
            default:      throw TweakStoreError.unsupportedType(url.pathExtension.lowercased())
            }
        } catch {
            // Never leave a half-imported directory behind.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private nonisolated static func importDylib(from url: URL, id: UUID, into directory: URL) throws -> Tweak {
        let name = url.lastPathComponent
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: url, to: destination)

        return Tweak(id: id,
                     name: url.deletingPathExtension().lastPathComponent,
                     kind: .dylib,
                     packageIdentifier: nil,
                     version: nil,
                     dylibPaths: [name],
                     importedAt: Date(),
                     sizeInBytes: Paths.sizeOfDirectory(directory),
                     filterPlistNames: [])
    }

    private nonisolated static func importDeb(from url: URL, id: UUID, into directory: URL) throws -> Tweak {
        // Unpack into a scratch directory first: DebExtractor creates its own
        // subdirectory, and the payload should end up flat under `directory`.
        let scratch = Paths.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let package = try DebExtractor.extract(deb: url, into: scratch)

        let fm = FileManager.default
        var dylibPaths: [String] = []
        for dylib in package.dylibs {
            let name = dylib.lastPathComponent
            let destination = directory.appendingPathComponent(name)
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: dylib, to: destination)
            dylibPaths.append(name)
        }

        return Tweak(id: id,
                     name: package.name ?? url.deletingPathExtension().lastPathComponent,
                     kind: .deb,
                     packageIdentifier: package.identifier,
                     version: package.version,
                     dylibPaths: dylibPaths,
                     importedAt: Date(),
                     sizeInBytes: Paths.sizeOfDirectory(directory),
                     filterPlistNames: package.filterPlists.map(\.lastPathComponent))
    }

    // MARK: Deleting

    func delete(_ tweak: Tweak) {
        try? FileManager.default.removeItem(at: tweak.directory)
        tweaks.removeAll { $0.id == tweak.id }
        persist()
    }

    // MARK: Private

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(tweaks) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
