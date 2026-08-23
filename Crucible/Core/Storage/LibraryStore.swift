//
//  LibraryStore.swift
//  Crucible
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

enum LibraryStoreError: LocalizedError {
    case notAnIPA
    case copyFailed(underlying: Error)

    var errorDescription: String? {
        switch self {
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

    var totalBytesOnDisk: Int64 {
        (unsigned + signed).reduce(0) { $0 + $1.fileSize }
    }

    // MARK: Importing

    /// Copies an .ipa chosen in Files into the Library as an unsigned original.
    @discardableResult
    func importIPA(from url: URL, sourceName: String? = nil) throws -> LibraryItem {
        SideloadStatsStore.shared.recordImport()
        guard url.pathExtension.lowercased() == "ipa" else {
            throw LibraryStoreError.notAnIPA
        }

        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let id = UUID()
        let fileName = "\(id.uuidString).ipa"
        let destination = Paths.originals.appendingPathComponent(fileName)

        do {
            try FileManager.default.copyItem(at: url, to: destination)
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

        return try insert(id: UUID(),
                          displayName: displayName,
                          bundleIdentifier: bundleIdentifier,
                          version: version,
                          kind: .signed,
                          fileName: fileURL.lastPathComponent,
                          fileURL: fileURL,
                          sourceName: sourceName,
                          originalItemID: originalItemID,
                          certificateID: certificateID,
                          iconCandidates: iconCandidates)
    }

    // MARK: Deleting

    func delete(_ item: LibraryItem) {
        let request = CDLibraryItem.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            stack.viewContext.delete(row)
        }
        stack.saveViewContext()
        try? FileManager.default.removeItem(at: item.fileURL)
        try? FileManager.default.removeItem(at: item.iconURL)
        reload()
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
        row.originalItemID = originalItemID
        row.certificateID = certificateID

        stack.saveViewContext()
        reload()

        guard let created = item(id: id) else { throw CertificateStoreError.saveFailed }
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
                    originalItemID: row.originalItemID,
                    certificateID: row.certificateID)
    }
}
