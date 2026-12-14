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
    /// When this bundle identifier was first installed, as opposed to last.
    ///
    /// `installedAt` moves forward on every re-install and every re-sign, so
    /// it cannot answer the question an App ID budget asks: when did this
    /// identifier first need registering. Nil for rows written before Rubidium
    /// recorded it; `AppIDBudget` treats those as old, which understates spend
    /// rather than falsely reporting somebody out of budget.
    var firstInstalledAt: Date?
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
                         firstInstalledAt: $0.firstInstalledAt,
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
        let isNew: Bool
        if let existing = try? stack.viewContext.fetch(request).first {
            row = existing
            isNew = false
        } else {
            row = CDInstalledApp(context: stack.viewContext)
            // Must be assigned before anything reads it: `id` is a
            // non-optional @NSManaged property and is unset on a new object.
            row.id = UUID()
            isNew = true
        }

        DetectionMarker.claim(bundleIdentifier)
        row.bundleIdentifier = bundleIdentifier
        row.displayName = displayName
        row.version = version

        // Before `installedAt` moves. A row that predates this field gets the
        // oldest evidence there is - the install date about to be overwritten -
        // which is the closest honest answer and errs towards "long ago".
        if row.firstInstalledAt == nil {
            row.firstInstalledAt = isNew ? Date() : row.installedAt
        }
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
        DetectionMarker.unclaim(row.bundleIdentifier)
        stack.viewContext.delete(row)
        stack.saveViewContext()
        reload()
    }

    /// Brings the records in line with what is really on the device.
    ///
    /// An app that is there is confirmed, with the version iOS reports. One
    /// that is gone - deleted from the home screen - is dropped, unless it was
    /// recorded in the last few minutes, when iOS may simply not have finished
    /// installing it. Callers only pass a list they trust to be complete.
    func reconcile(with device: [DeviceApp], now: Date = Date(), grace: TimeInterval = 600) {
        let present = Dictionary(device.map { ($0.bundleIdentifier, $0) },
                                 uniquingKeysWith: { first, _ in first })
        var changed = false

        for row in (try? stack.viewContext.fetch(CDInstalledApp.fetchRequest())) ?? [] {
            if let found = present[row.bundleIdentifier] {
                if row.confirmedAt == nil { row.confirmedAt = now; changed = true }
                if let version = found.version, version != row.version {
                    row.version = version; changed = true
                }
            } else if now.timeIntervalSince(row.installedAt) > grace {
                DetectionMarker.unclaim(row.bundleIdentifier)
                stack.viewContext.delete(row)
                changed = true
            }
        }

        if changed {
            stack.saveViewContext()
            reload()
        }
    }

    /// Applies what the install markers say (see `DetectionMarker`).
    ///
    /// `present` apps are confirmed. An app is dropped only if its marker has
    /// answered before and now does not - that is the user deleting it - and
    /// it was not recorded moments ago.
    func reconcile(markersPresent present: Set<String>, now: Date = Date(), grace: TimeInterval = 600) {
        var changed = false
        for row in (try? stack.viewContext.fetch(CDInstalledApp.fetchRequest())) ?? [] {
            let identifier = row.bundleIdentifier
            if present.contains(identifier) {
                DetectionMarker.markSeen(identifier)
                if row.confirmedAt == nil { row.confirmedAt = now; changed = true }
            } else if DetectionMarker.hasBeenSeen(identifier),
                      now.timeIntervalSince(row.installedAt) > grace {
                stack.viewContext.delete(row)
                DetectionMarker.unclaim(identifier)
                changed = true
            }
        }
        if changed {
            stack.saveViewContext()
            reload()
        }
    }

    func forget(_ app: InstalledApp) {
        let request = CDInstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", app.id as CVarArg)

        if let row = try? stack.viewContext.fetch(request).first {
            DetectionMarker.unclaim(row.bundleIdentifier)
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
