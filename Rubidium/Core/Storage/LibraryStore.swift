//
//  LibraryStore.swift
//  Rubidium
//
//  The Library: unsigned originals and the signed output built from them.
//
//  Originals are kept indefinitely and only removed by the user, because a
//  certificate expiring is a routine event and re-signing must not require
//  re-downloading an app whose source may have gone away.
//

import Combine
import CoreData
import Foundation

struct LibraryItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let displayName: String
    let bundleIdentifier: String?
    let version: String?
    let kind: LibraryItemKind
    let fileName: String
    let fileSize: Int64
    let createdAt: Date
    let sourceName: String?
    /// The repository listing this came from, by the repository's own name for
    /// it. Nil for a file imported from Files, and for rows written before
    /// Rubidium recorded it.
    let sourceAppName: String?
    let originalItemID: UUID?
    let certificateID: UUID?

    var fileURL: URL {
        switch kind {
        case .unsigned: return Paths.originals.appendingPathComponent(fileName)
        case .signed:   return Paths.signed.appendingPathComponent(fileName)
        }
    }

    var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// Deterministic path for this item's extracted icon - not stored in
    /// CoreData, just derived from the id. May not exist: IPAIconReader only
    /// finds loose-file icons, not ones packed into an asset catalog.
    var iconURL: URL {
        Paths.libraryIcons.appendingPathComponent("\(id.uuidString).png")
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

/// One app in the Library: the IPA that came in, and what was signed from it.
///
/// The Library used to list these as separate Signed and Imported rows, so an
/// app that had been signed appeared twice.
struct LibraryEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let original: LibraryItem?
    /// Newest first. Never empty when `original` is nil.
    let signedCopies: [LibraryItem]

    init(id: UUID? = nil, original: LibraryItem?, signedCopies: [LibraryItem]) {
        precondition(original != nil || !signedCopies.isEmpty, "An entry needs at least one item")
        self.original = original
        self.signedCopies = signedCopies.sorted { $0.createdAt > $1.createdAt }
        self.id = id ?? original?.id ?? self.signedCopies[0].id
    }

    var latestSigned: LibraryItem? { signedCopies.first }

    /// The copy whose name, version and icon the row shows. The latest signed
    /// copy, when there is one, because that is what gets installed: signing
    /// can change the name, identifier or icon.
    var shown: LibraryItem { latestSigned ?? original! }

    /// Every item in the entry, original first.
    var items: [LibraryItem] { (original.map { [$0] } ?? []) + signedCopies }

    var lastChanged: Date { items.map(\.createdAt).max() ?? .distantPast }
}

enum LibraryStoreError: LocalizedError {
    case notAnIPA
    case copyFailed(underlying: Error)
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed:
            return "The file could not be added to the Library."
        case .notAnIPA:
            return "Only .ipa files can be added to the Library."
        case .copyFailed(let underlying):
            return "Could not import the file: \(underlying.localizedDescription)"
        }
    }
}

@MainActor
final class LibraryStore: ObservableObject {

    @Published private(set) var unsigned: [LibraryItem] = []
    @Published private(set) var signed: [LibraryItem] = []

    /// Whether an original is thrown away once something has been signed from
    /// it - see `Preferences.usesUnifiedInstall`.
    ///
    /// The default is off, and the reason is in this file's header: a
    /// certificate expiring is routine, and keeping the original is what lets
    /// a re-sign happen without re-downloading an app whose source may have
    /// gone away.
    var unifiesInstalls = false

    /// Whether an original survives being signed from.
    ///
    /// Separate from `unifiesInstalls` on purpose, though the two arrived
    /// together. Library shows one row per app either way - `entries` pairs
    /// an original with its signed copies rather than deleting anything. Deleting the original saves
    /// disk and costs a full re-download at every re-sign, which is a trade
    /// worth offering and the wrong thing to bundle into a display mode.
    var keepsOriginals = true

    /// One entry per app: each original with everything signed from it.
    var entries: [LibraryEntry] {
        Self.entries(unsigned: unsigned, signed: signed)
    }

    /// Groups signed copies under the original they were built from.
    ///
    /// What "per app" means here is the original, not the bundle identifier: a
    /// bundle identifier carries dozens of separately curated mods, so folding
    /// on it would hide one person's build behind another's. A signed item
    /// records the original it was built from, so the pairing is exact.
    ///
    /// Signed copies whose original has been deleted (Keep Originals off, or
    /// deleted by hand) still group with each other by that original's id, and
    /// one with no recorded original stands alone. Nothing is dropped: every
    /// item belongs to exactly one entry, so everything stays reachable to
    /// install, export or delete. Newest activity first.
    nonisolated static func entries(unsigned: [LibraryItem],
                                    signed: [LibraryItem]) -> [LibraryEntry] {
        var copies: [UUID: [LibraryItem]] = [:]
        for item in signed {
            copies[item.originalItemID ?? item.id, default: []].append(item)
        }

        var entries = unsigned.map { original in
            LibraryEntry(original: original, signedCopies: copies.removeValue(forKey: original.id) ?? [])
        }
        entries += copies.map { key, items in
            LibraryEntry(id: key, original: nil, signedCopies: items)
        }
        return entries.sorted { $0.lastChanged > $1.lastChanged }
    }

    /// Deletes an app from the Library: its original and every signed copy.
    func delete(_ entry: LibraryEntry) {
        for item in entry.items { delete(item) }
    }

    /// The originals that a merge would delete, and what they take up.
    ///
    /// Only originals something has already been signed from: an original with
    /// no signed copy is the only copy there is, and deleting it would delete
    /// the app rather than deduplicate it.
    var mergeableOriginals: [LibraryItem] {
        let signedOriginalIDs = Set(signed.compactMap(\.originalItemID))
        return unsigned.filter { signedOriginalIDs.contains($0.id) }
    }

    /// Originals nothing would need again, newest first.
    ///
    /// An original is worth keeping while an installed app points at it: that
    /// is the file a rollover re-signs from, and without it the rollover has to
    /// find the build in a repository and download it again - assuming the
    /// repository still carries it, which for a modded build is not a given.
    /// Anything else with a signed copy beside it is just disk.
    func originalsNotNeeded(by installed: [InstalledApp]) -> [LibraryItem] {
        Self.originalsNotNeeded(unsigned: unsigned, signed: signed, installed: installed)
    }

    static func originalsNotNeeded(unsigned: [LibraryItem],
                                   signed: [LibraryItem],
                                   installed: [InstalledApp]) -> [LibraryItem] {
        // Only originals something has already been signed from - an original
        // with no signed copy is the only copy of that app there is.
        let hasSignedCopy = Set(signed.compactMap(\.originalItemID))
        let stillReferenced = Set(installed.compactMap(\.libraryItemID))

        return unsigned
            .filter { hasSignedCopy.contains($0.id) && !stillReferenced.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// A signature already on disk that a queue can install instead of making
    /// a new one.
    ///
    /// Re-signing an app is minutes of work that produces a byte-identical
    /// result when nothing has changed, and something has to notice that -
    /// otherwise the background stager signs an app overnight and the queue
    /// the user starts in the morning signs it all over again.
    ///
    /// "Nothing has changed" means the same original, the same certificate,
    /// and a signature made since the last edit to the signing options. The
    /// last of those is why this takes a date rather than reading it: options
    /// live in files, not in the Library.
    func reusableSignature(of originalID: UUID,
                           certificateID: UUID,
                           optionsChangedAt: Date) -> LibraryItem? {
        Self.reusableSignature(among: signed.filter(\.fileExists),
                               of: originalID,
                               certificateID: certificateID,
                               optionsChangedAt: optionsChangedAt)
    }

    static func reusableSignature(among signed: [LibraryItem],
                                  of originalID: UUID,
                                  certificateID: UUID,
                                  optionsChangedAt: Date) -> LibraryItem? {
        signed
            .filter { $0.originalItemID == originalID
                   && $0.certificateID == certificateID
                   && $0.createdAt > optionsChangedAt }
            .max { $0.createdAt < $1.createdAt }
    }

    private let stack: CoreDataStack

    init(stack: CoreDataStack = .shared) {
        self.stack = stack
        reload()
    }

    // MARK: Reading

    func reload() {
        let request = CDLibraryItem.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]

        let rows = (try? stack.viewContext.fetch(request)) ?? []
        let items = rows.map(Self.makeItem)

        unsigned = items.filter { $0.kind == .unsigned }
        signed   = items.filter { $0.kind == .signed }
    }

    func item(id: UUID) -> LibraryItem? {
        (unsigned + signed).first { $0.id == id }
    }

    /// The unsigned originals downloaded for one specific repository listing,
    /// newest first.
    ///
    /// Deliberately not "every unsigned item carrying this bundle identifier".
    /// A bundle identifier is not an app here: `com.burbn.instagram` alone is
    /// carried as dozens of separately curated mods, so that broader test
    /// answers "somebody's build of this app is on disk", which is not the
    /// question the screens asking it need answered. Answering it wrongly puts
    /// a Sign button on one mod's page over another mod's file.
    ///
    /// A row with no recorded listing name never matches. That is the safe
    /// direction: a miss costs a redundant download, while a false match signs
    /// a stranger's build under the name the user was looking at, and those
    /// costs are not comparable.
    func unsignedOriginals(forListing listingName: String,
                           sourceName: String,
                           bundleIdentifier: String) -> [LibraryItem] {
        unsigned.filter {
            $0.bundleIdentifier == bundleIdentifier
                && $0.sourceAppName == listingName
                && $0.sourceName == sourceName
        }
    }

    /// The unsigned original a listing's Get button counts as already
    /// downloaded: that listing's build at the repository's version if there is
    /// one, otherwise its newest build. The repository's declared version and
    /// the IPA's own often disagree, and offering a second download because of
    /// that is worse than signing the build that is already here.
    func downloadedOriginal(forListing listingName: String,
                            sourceName: String,
                            bundleIdentifier: String,
                            version: String?) -> LibraryItem? {
        Self.downloadedOriginal(in: unsigned,
                                forListing: listingName,
                                sourceName: sourceName,
                                bundleIdentifier: bundleIdentifier,
                                version: version)
    }

    nonisolated static func downloadedOriginal(in items: [LibraryItem],
                                   forListing listingName: String,
                                   sourceName: String,
                                   bundleIdentifier: String,
                                   version: String?) -> LibraryItem? {
        let candidates = items
            .filter {
                $0.kind == .unsigned
                    && $0.bundleIdentifier == bundleIdentifier
                    && $0.sourceAppName == listingName
                    && $0.sourceName == sourceName
            }
            .sorted { $0.createdAt > $1.createdAt }
        return candidates.first { version != nil && $0.version == version } ?? candidates.first
    }

    var totalBytesOnDisk: Int64 {
        (unsigned + signed).reduce(0) { $0 + $1.fileSize }
    }

    // MARK: Importing

    /// Copies an .ipa into the Library as an unsigned original.
    ///
    /// `sourceAppName` is the repository's own name for the listing, which the
    /// downloader knows and a file picked in Files does not. It is what later
    /// tells two mods sharing a bundle identifier apart - see
    /// `unsignedOriginals(forListing:sourceName:bundleIdentifier:)`.
    @discardableResult
    func importIPA(from url: URL,
                   sourceName: String? = nil,
                   sourceAppName: String? = nil,
                   moveIfPossible: Bool = false) throws -> LibraryItem {
        guard url.pathExtension.lowercased() == "ipa" else {
            throw LibraryStoreError.notAnIPA
        }

        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let id = UUID()
        let fileName = "\(id.uuidString).ipa"
        let destination = Paths.originals.appendingPathComponent(fileName)

        do {
            // `moveIfPossible` is only for a file this call already owns
            // exclusively - `AppDownloader` writes into its own scratch
            // directory and deletes it right after this returns either way,
            // so copying first just doubled peak disk use (and the time to
            // copy) for no benefit. A security-scoped pick from Files must
            // still be copied: moving it would remove the user's file from
            // wherever they picked it from, which they did not ask for.
            if moveIfPossible {
                try FileManager.default.moveItem(at: url, to: destination)
            } else {
                try FileManager.default.copyItem(at: url, to: destination)
            }
        } catch {
            throw LibraryStoreError.copyFailed(underlying: error)
        }

        // Read the real name and bundle ID out of the archive rather than
        // trusting the filename, which is often a download slug.
        let metadata = (try? IPAMetadataReader.read(ipa: destination))

        return try insert(id: id,
                          displayName: metadata?.displayName
                            ?? url.deletingPathExtension().lastPathComponent,
                          bundleIdentifier: metadata?.bundleIdentifier,
                          version: metadata?.version,
                          kind: .unsigned,
                          fileName: fileName,
                          fileURL: destination,
                          sourceName: sourceName,
                          sourceAppName: sourceAppName,
                          originalItemID: nil,
                          certificateID: nil,
                          iconCandidates: metadata?.iconCandidates ?? [])
    }

    /// Records a freshly signed IPA, linking it back to the original it came from.
    @discardableResult
    func registerSigned(fileURL: URL,
                        displayName: String,
                        bundleIdentifier: String?,
                        version: String?,
                        originalItemID: UUID?,
                        certificateID: UUID?,
                        sourceName: String?) throws -> LibraryItem {
        // Read fresh from the signed output rather than reusing the
        // original's candidates - signing can change the bundle (icon
        // overrides, ElleKit swaps), so the original's icon may not be the
        // signed app's icon.
        let iconCandidates = (try? IPAMetadataReader.read(ipa: fileURL))?.iconCandidates ?? []

        let signed = try insert(id: UUID(),
                          displayName: displayName,
                          bundleIdentifier: bundleIdentifier,
                          version: version,
                          kind: .signed,
                          fileName: fileURL.lastPathComponent,
                          fileURL: fileURL,
                          sourceName: sourceName,
                          // A signed output is addressed by its own id, never
                          // matched back to a listing, so this stays nil.
                          sourceAppName: nil,
                          originalItemID: originalItemID,
                          certificateID: certificateID,
                          iconCandidates: iconCandidates)

        // Only when the user has asked for the space back. This used to fire
        // for Unified Install, on the reasoning that the original had served
        // its purpose - but `entries` already shows one row per app
        // whether or not the original is on disk, so the deletion bought
        // nothing there and cost a re-download at every expiry.
        //
        // After the insert, never alongside it. This was a `defer`, which runs
        // on every exit including the one where `insert` throws - so a failed
        // registration deleted the original while producing nothing to replace
        // it, and for a build whose repository has since dropped it that copy
        // was the only one.
        if !keepsOriginals,
           let originalItemID,
           let original = unsigned.first(where: { $0.id == originalItemID }) {
            delete(original)
        }

        return signed
    }

    // MARK: Deleting

    func delete(_ item: LibraryItem) {
        let request = CDLibraryItem.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            stack.viewContext.delete(row)
        }
        // If the row survives, so must the file it points at.
        guard stack.saveViewContext() else {
            reload()
            return
        }
        try? FileManager.default.removeItem(at: item.fileURL)
        try? FileManager.default.removeItem(at: item.iconURL)
        reload()
    }

    /// Deletes every original that something has already been signed from.
    ///
    /// Irreversible: the .ipa files go, and re-signing those apps later - after
    /// a certificate expires, say - means downloading them again. Callers must
    /// confirm with the user first, naming what goes.
    @discardableResult
    func mergeOriginalsIntoSigned() -> (count: Int, bytes: Int64) {
        let doomed = mergeableOriginals
        let bytes = doomed.reduce(Int64(0)) { $0 + $1.fileSize }
        for item in doomed { delete(item) }
        return (doomed.count, bytes)
    }

    /// Removes signed output while keeping the originals, which is what the
    /// "delete after install" option wants.
    func deleteAllSigned() {
        for item in signed { delete(item) }
    }

    // MARK: Private

    private func insert(id: UUID,
                        displayName: String,
                        bundleIdentifier: String?,
                        version: String?,
                        kind: LibraryItemKind,
                        fileName: String,
                        fileURL: URL,
                        sourceName: String?,
                        sourceAppName: String?,
                        originalItemID: UUID?,
                        certificateID: UUID?,
                        iconCandidates: [String] = []) throws -> LibraryItem {

        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        // Best-effort: many apps pack their icon into an asset catalog this
        // can't read, and that's an expected miss, not a failure worth
        // surfacing - the row just falls back to a placeholder.
        if !iconCandidates.isEmpty,
           let data = IPAIconReader.iconData(ipa: fileURL, candidates: iconCandidates) {
            let destination = Paths.libraryIcons.appendingPathComponent("\(id.uuidString).png")
            try? data.write(to: destination, options: .atomic)
        }

        let row = CDLibraryItem(context: stack.viewContext)
        row.id = id
        row.displayName = displayName
        row.bundleIdentifier = bundleIdentifier
        row.version = version
        row.itemKind = kind
        row.fileName = fileName
        row.fileSize = size
        row.createdAt = Date()
        row.sourceName = sourceName
        row.sourceAppName = sourceAppName
        row.originalItemID = originalItemID
        row.certificateID = certificateID

        // Nothing would list or delete the file and icon written above if the
        // row never lands.
        guard stack.saveViewContext() else {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(
                at: Paths.libraryIcons.appendingPathComponent("\(id.uuidString).png"))
            reload()
            throw LibraryStoreError.saveFailed
        }
        reload()

        guard let created = item(id: id) else { throw LibraryStoreError.saveFailed }
        return created
    }

    private static func makeItem(_ row: CDLibraryItem) -> LibraryItem {
        LibraryItem(id: row.id,
                    displayName: row.displayName,
                    bundleIdentifier: row.bundleIdentifier,
                    version: row.version,
                    kind: row.itemKind,
                    fileName: row.fileName,
                    fileSize: row.fileSize,
                    createdAt: row.createdAt,
                    sourceName: row.sourceName,
                    sourceAppName: row.sourceAppName,
                    originalItemID: row.originalItemID,
                    certificateID: row.certificateID)
    }
}
