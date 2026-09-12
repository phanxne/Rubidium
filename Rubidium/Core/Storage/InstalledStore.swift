//
//  InstalledStore.swift
//  Rubidium
//
//  Rubidium's own record of what it installed.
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
    /// When the local server saw iOS actually read this app's payload.
    ///
    /// `nil` means the install was handed to iOS and nothing has corroborated
    /// it since - which is the normal state for a minute or two, and the
    /// permanent state when the handoff is the last thing that happened. It is
    /// not the same as failure: an app can be installed and never confirmed,
    /// because the confirming code only runs if Rubidium is still scheduled
    /// when the transfer ends. What it rules out is the opposite mistake -
    /// presenting a row Rubidium merely *asked* for as something that is on
    /// the device.
    var confirmedAt: Date?

    var isConfirmed: Bool { confirmedAt != nil }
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
                         libraryItemID: $0.libraryItemID,
                         confirmedAt: $0.confirmedAt)
        }
    }

    func app(withBundleIdentifier identifier: String) -> InstalledApp? {
        apps.first { $0.bundleIdentifier == identifier }
    }

    /// Records an install attempt, unconfirmed. Re-installing the same bundle
    /// ID replaces the entry rather than adding a duplicate.
    ///
    /// Returns the row's id so the caller can confirm or withdraw it once the
    /// server knows what iOS did with the payload.
    @discardableResult
    func record(bundleIdentifier: String,
                displayName: String,
                version: String?,
                sourceName: String?,
                certificateID: UUID?,
                libraryItemID: UUID?) -> UUID {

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
        // A re-install is a fresh attempt: whatever confirmed the last one says
        // nothing about this one.
        row.confirmedAt = nil

        stack.saveViewContext()
        reload()
        return row.id
    }

    /// Marks a recorded install as corroborated - the payload was read off the
    /// local server, so something on the device asked for it and got it.
    func confirm(id: UUID) {
        let request = CDInstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)

        guard let row = try? stack.viewContext.fetch(request).first else { return }
        row.confirmedAt = Date()
        stack.saveViewContext()
        reload()
    }

    /// Withdraws a record there is positive evidence against - an install iOS
    /// never began. Distinct from `forget(_:)`, which is the user hiding a row
    /// they know about.
    func withdraw(id: UUID) {
        let request = CDInstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)

        guard let row = try? stack.viewContext.fetch(request).first else { return }
        stack.viewContext.delete(row)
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
