//
//  CoreDataStack.swift
//  Rubidium
//
//  The managed object model is built in code rather than from an .xcdatamodeld.
//
//  This is a deliberate choice: a hand-authored .xcdatamodeld cannot be
//  type-checked and fails at runtime with unhelpful errors, whereas this
//  version is verified by the compiler and diffs readably in review. Behaviour
//  is otherwise identical - same NSPersistentContainer, same migration rules.
//
//  Entities for all four tabs are declared up front so later work adds no
//  store migration.
//

import CoreData
import Foundation

// MARK: - Entity names

enum Entity {
    static let certificate = "CDCertificate"
    static let source      = "CDSource"
    static let storeApp    = "CDStoreApp"
    static let appVersion  = "CDAppVersion"
    static let newsItem    = "CDNewsItem"
    static let libraryItem = "CDLibraryItem"
    static let installed   = "CDInstalledApp"
}

// MARK: - Stack

final class CoreDataStack {

    static let shared = CoreDataStack()

    let container: NSPersistentContainer

    var viewContext: NSManagedObjectContext { container.viewContext }

    private init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "Rubidium",
                                          managedObjectModel: Self.makeModel())

        let description = container.persistentStoreDescriptions.first
        if inMemory {
            description?.url = URL(fileURLWithPath: "/dev/null")
        } else {
            description?.url = Paths.applicationSupport.appendingPathComponent("Rubidium.sqlite")
        }
        description?.shouldMigrateStoreAutomatically = true
        description?.shouldInferMappingModelAutomatically = true

        container.loadPersistentStores { [container] _, error in
            if let error {
                // A corrupt store must not brick the app: the only truly
                // irreplaceable data (the signing identity and its password)
                // lives in the Keychain, and repositories re-fetch. Rebuild
                // and carry on - which means actually loading the fresh store
                // this deletes, not just deleting the old one and stopping.
                // Without the second `loadPersistentStores` call, every
                // `fetch` for the rest of the session silently returned an
                // empty array and every `save()` threw, on top of the data
                // that had already been deleted.
                assertionFailure("Core Data load failed: \(error)")
                Self.destroyStore()
                container.loadPersistentStores { _, retryError in
                    if let retryError {
                        assertionFailure("Core Data load failed after rebuilding the store: \(retryError)")
                    }
                }
            }
        }

        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
    }

    /// For tests.
    static func makeInMemory() -> CoreDataStack {
        CoreDataStack(inMemory: true)
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }

    /// Saves the view context and reports whether it worked.
    ///
    /// A failed save is rolled back, so the caller must know: files and
    /// Keychain items written before the save are then orphaned, and ones
    /// removed after it would leave a restored row with nothing behind it.
    @discardableResult
    func saveViewContext() -> Bool {
        guard viewContext.hasChanges else { return true }
        do {
            try viewContext.save()
            return true
        } catch {
            viewContext.rollback()
            assertionFailure("Core Data save failed: \(error)")
            return false
        }
    }

    private static func destroyStore() {
        let url = Paths.applicationSupport.appendingPathComponent("Rubidium.sqlite")
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(
                at: URL(fileURLWithPath: url.path + suffix))
        }
    }

    // MARK: - Model

    private static func makeModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()

        // -- Certificates ---------------------------------------------------
        let certificate = entity(Entity.certificate, CDCertificate.self, [
            attribute("id",                    .UUIDAttributeType),
            attribute("name",                  .stringAttributeType),
            attribute("teamIdentifier",        .stringAttributeType, optional: true),
            attribute("appIdentifier",         .stringAttributeType, optional: true),
            attribute("expirationDate",        .dateAttributeType,   optional: true),
            attribute("createdAt",             .dateAttributeType),
            attribute("keychainAccount",       .stringAttributeType),
            attribute("keyFormat",             .stringAttributeType, optional: true),
            attribute("profileFilename",       .stringAttributeType),
            attribute("provisionedDeviceCount", .integer32AttributeType, defaultValue: 0),
            attribute("entitlementsJSON",      .stringAttributeType, optional: true),
            attribute("isDefault",             .booleanAttributeType, defaultValue: false)
        ])

        // -- Repositories ---------------------------------------------------
        let source = entity(Entity.source, CDSource.self, [
            attribute("id",             .UUIDAttributeType),
            attribute("url",            .stringAttributeType),
            attribute("identifier",     .stringAttributeType, optional: true),
            attribute("name",           .stringAttributeType, optional: true),
            attribute("subtitle",       .stringAttributeType, optional: true),
            attribute("summary",        .stringAttributeType, optional: true),
            attribute("iconURL",        .stringAttributeType, optional: true),
            attribute("headerURL",      .stringAttributeType, optional: true),
            attribute("website",        .stringAttributeType, optional: true),
            attribute("tintColor",      .stringAttributeType, optional: true),
            attribute("isNSFW",         .booleanAttributeType, defaultValue: false),
            attribute("lastRefreshed",  .dateAttributeType,   optional: true),
            attribute("sortIndex",      .integer32AttributeType, defaultValue: 0),
            attribute("featuredJSON",   .stringAttributeType, optional: true),
            // Conditional-request validators, so an unchanged repository costs
            // one round trip and no re-parsing.
            attribute("etag",           .stringAttributeType, optional: true),
            attribute("lastModified",   .stringAttributeType, optional: true),
            // Which build's parser wrote this source's rows - see
            // `SourceStore.parserGeneration`. Zero for anything stored before
            // this attribute existed, which is exactly the "re-parse it"
            // value.
            attribute("parserGeneration", .integer32AttributeType, defaultValue: 0)
        ])

        let storeApp = entity(Entity.storeApp, CDStoreApp.self, [
            attribute("id",                   .UUIDAttributeType),
            attribute("bundleIdentifier",     .stringAttributeType),
            attribute("name",                 .stringAttributeType),
            attribute("developerName",        .stringAttributeType, optional: true),
            attribute("subtitle",             .stringAttributeType, optional: true),
            attribute("localizedDescription", .stringAttributeType, optional: true),
            attribute("iconURL",              .stringAttributeType, optional: true),
            attribute("tintColor",            .stringAttributeType, optional: true),
            attribute("category",             .stringAttributeType, optional: true),
            attribute("screenshotsJSON",      .stringAttributeType, optional: true),
            attribute("permissionsJSON",      .stringAttributeType, optional: true),
            attribute("isPatreonGated",       .booleanAttributeType, defaultValue: false)
        ])

        let appVersion = entity(Entity.appVersion, CDAppVersion.self, [
            attribute("id",                   .UUIDAttributeType),
            attribute("version",              .stringAttributeType),
            attribute("buildVersion",         .stringAttributeType, optional: true),
            attribute("marketingVersion",     .stringAttributeType, optional: true),
            attribute("date",                 .dateAttributeType,   optional: true),
            attribute("localizedDescription", .stringAttributeType, optional: true),
            attribute("downloadURL",          .stringAttributeType),
            attribute("size",                 .integer64AttributeType, defaultValue: 0),
            attribute("minOSVersion",         .stringAttributeType, optional: true),
            attribute("maxOSVersion",         .stringAttributeType, optional: true),
            // Source order is meaningful: AltStore treats the first compatible
            // entry as latest, regardless of date.
            attribute("sortIndex",            .integer32AttributeType, defaultValue: 0)
        ])

        let newsItem = entity(Entity.newsItem, CDNewsItem.self, [
            attribute("id",         .UUIDAttributeType),
            attribute("identifier", .stringAttributeType),
            attribute("title",      .stringAttributeType),
            attribute("caption",    .stringAttributeType, optional: true),
            attribute("date",       .dateAttributeType,   optional: true),
            attribute("tintColor",  .stringAttributeType, optional: true),
            attribute("imageURL",   .stringAttributeType, optional: true),
            attribute("url",        .stringAttributeType, optional: true),
            attribute("appID",      .stringAttributeType, optional: true)
        ])

        // -- Library and installs -------------------------------------------
        let libraryItem = entity(Entity.libraryItem, CDLibraryItem.self, [
            attribute("id",                 .UUIDAttributeType),
            attribute("displayName",        .stringAttributeType),
            attribute("bundleIdentifier",   .stringAttributeType, optional: true),
            attribute("version",            .stringAttributeType, optional: true),
            attribute("kind",               .stringAttributeType),   // unsigned | signed
            attribute("fileName",           .stringAttributeType),
            attribute("fileSize",           .integer64AttributeType, defaultValue: 0),
            attribute("createdAt",          .dateAttributeType),
            attribute("sourceName",         .stringAttributeType, optional: true),
            // Backs `CDLibraryItem.sourceAppName` under its original attribute
            // name - see that property's comment for why the on-disk name
            // must not change.
            attribute("sourceAppBundleID",  .stringAttributeType, optional: true),
            attribute("originalItemID",     .UUIDAttributeType,   optional: true),
            attribute("certificateID",      .UUIDAttributeType,   optional: true),
            attribute("optionsJSON",        .stringAttributeType, optional: true),
            attribute("iconFileName",       .stringAttributeType, optional: true)
        ])

        let installed = entity(Entity.installed, CDInstalledApp.self, [
            attribute("id",               .UUIDAttributeType),
            attribute("bundleIdentifier", .stringAttributeType),
            attribute("displayName",      .stringAttributeType),
            attribute("version",          .stringAttributeType, optional: true),
            attribute("installedAt",      .dateAttributeType),
            attribute("sourceName",       .stringAttributeType, optional: true),
            attribute("certificateID",    .UUIDAttributeType,   optional: true),
            attribute("libraryItemID",    .UUIDAttributeType,   optional: true),
            attribute("iconFileName",     .stringAttributeType, optional: true),
            // Optional and additive on purpose. The model is built in code, so
            // its version hash changes whenever this list does - inference can
            // handle a new optional attribute, but not a rename, which is what
            // cost an existing store once already. See `InstalledApp`.
            attribute("confirmedAt",      .dateAttributeType,   optional: true),
            // When this bundle identifier was first installed, as opposed to
            // last. The App ID behind it was registered then and is reused by
            // every re-sign since, which is the whole point of tracking it
            // separately - see `AppIDBudget`.
            attribute("firstInstalledAt", .dateAttributeType,   optional: true)
        ])

        // -- Relationships ---------------------------------------------------
        relate(source, "apps", to: storeApp, inverse: "source",
               toMany: true, deleteRule: .cascadeDeleteRule)
        relate(source, "news", to: newsItem, inverse: "source",
               toMany: true, deleteRule: .cascadeDeleteRule)
        relate(storeApp, "versions", to: appVersion, inverse: "app",
               toMany: true, deleteRule: .cascadeDeleteRule)

        model.entities = [certificate, source, storeApp, appVersion,
                          newsItem, libraryItem, installed]
        return model
    }

    // MARK: Model builders

    private static func entity(_ name: String,
                               _ managedClass: AnyClass,
                               _ properties: [NSAttributeDescription]) -> NSEntityDescription {
        let description = NSEntityDescription()
        description.name = name
        description.managedObjectClassName = NSStringFromClass(managedClass)
        description.properties = properties
        return description
    }

    private static func attribute(_ name: String,
                                  _ type: NSAttributeType,
                                  optional: Bool = false,
                                  defaultValue: Any? = nil) -> NSAttributeDescription {
        let description = NSAttributeDescription()
        description.name = name
        description.attributeType = type
        description.isOptional = optional
        if let defaultValue { description.defaultValue = defaultValue }
        return description
    }

    /// Wires a two-way relationship and its inverse in one call - forgetting the
    /// inverse is the classic source of silent Core Data corruption.
    private static func relate(_ from: NSEntityDescription,
                               _ name: String,
                               to target: NSEntityDescription,
                               inverse inverseName: String,
                               toMany: Bool,
                               deleteRule: NSDeleteRule) {
        let forward = NSRelationshipDescription()
        forward.name = name
        forward.destinationEntity = target
        forward.deleteRule = deleteRule
        forward.minCount = 0
        forward.maxCount = toMany ? 0 : 1
        forward.isOptional = true

        let backward = NSRelationshipDescription()
        backward.name = inverseName
        backward.destinationEntity = from
        backward.deleteRule = .nullifyDeleteRule
        backward.minCount = 0
        backward.maxCount = 1
        backward.isOptional = true

        forward.inverseRelationship = backward
        backward.inverseRelationship = forward

        from.properties.append(forward)
        target.properties.append(backward)
    }
}
