//
//  InstalledStore.swift
//  Crucible
//
//  Crucible's own record of what it installed.
//
//  iOS gives third-party apps no way to enumerate installed applications, so
//  this list is a record of install *attempts that were handed to the system*,
//  not a verified inventory. It drifts when an app is deleted from the home
//  screen or when the user declines the system prompt. The UI says so.
//

import Combine
import CoreData
import Foundation

struct InstalledApp: Identifiable, Equatable {
    let id: UUID
    let bundleIdentifier: String
    let displayName: String
    let version: String?
    let installedAt: Date
    let sourceName: String?
    let certificateID: UUID?
    /// The unsigned original this was built from, for re-signing.
    let libraryItemID: UUID?
}

@MainActor
final class InstalledStore: ObservableObject {

    @Published private(set) var apps: [InstalledApp] = []

    private let stack: CoreDataStack

    init(stack: CoreDataStack = .shared) {
        self.stack = stack
        reload()
    }

    func reload() {
        let request = CDInstalledApp.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "installedAt", ascending: false)]

        apps = ((try? stack.viewContext.fetch(request)) ?? []).map {
            InstalledApp(id: $0.id,
                         bundleIdentifier: $0.bundleIdentifier,
                         displayName: $0.displayName,
                         version: $0.version,
                         installedAt: $0.installedAt,
                         sourceName: $0.sourceName,
                         certificateID: $0.certificateID,
                         libraryItemID: $0.libraryItemID)
        }
    }

    func app(withBundleIdentifier identifier: String) -> InstalledApp? {
        apps.first { $0.bundleIdentifier == identifier }
    }

    /// Records an install. Re-installing the same bundle ID replaces the entry
    /// rather than adding a duplicate.
    func record(bundleIdentifier: String,
                displayName: String,
                version: String?,
                sourceName: String?,
                certificateID: UUID?,
                libraryItemID: UUID?) {

        let request = CDInstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "bundleIdentifier == %@", bundleIdentifier)

        let row: CDInstalledApp
        if let existing = try? stack.viewContext.fetch(request).first {
            row = existing
        } else {
            row = CDInstalledApp(context: stack.viewContext)
            // Must be assigned before anything reads it: `id` is a
            // non-optional @NSManaged property and is unset on a new object.
            row.id = UUID()
        }

        row.bundleIdentifier = bundleIdentifier
        row.displayName = displayName
        row.version = version
        row.installedAt = Date()
        row.sourceName = sourceName
        row.certificateID = certificateID
        row.libraryItemID = libraryItemID

        stack.saveViewContext()
        reload()
    }

    func forget(_ app: InstalledApp) {
        let request = CDInstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", app.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            stack.viewContext.delete(row)
        }
        stack.saveViewContext()
        reload()
    }

    /// Apps signed with a certificate that is expired or close to it.
    func appsNeedingResign(certificates: [StoredCertificate]) -> [InstalledApp] {
        let atRisk = Set(certificates
            .filter { $0.status.isCritical || $0.status.isWarning }
            .map(\.id))
        guard !atRisk.isEmpty else { return [] }
        return apps.filter { $0.certificateID.map(atRisk.contains) ?? false }
    }
}
