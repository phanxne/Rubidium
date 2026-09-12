//
//  ManagedObjects.swift
//  Rubidium
//
//  NSManagedObject subclasses for the code-defined model in CoreDataStack.
//
//  Written by hand rather than generated, because the model itself is code.
//  Property names here must match the attribute names declared there.
//

import CoreData
import Foundation

// MARK: - Certificates

@objc(CDCertificate)
final class CDCertificate: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var name: String
    @NSManaged var teamIdentifier: String?
    @NSManaged var appIdentifier: String?
    @NSManaged var expirationDate: Date?
    @NSManaged var createdAt: Date
    /// Keychain account holding the key file, its certificate and its password.
    @NSManaged var keychainAccount: String
    /// Raw value of `SigningIdentityFormat`. Absent on identities imported
    /// before Rubidium accepted anything but a p12, which were all p12s.
    @NSManaged var keyFormat: String?
    /// Filename inside `Paths.profiles`.
    @NSManaged var profileFilename: String
    @NSManaged var provisionedDeviceCount: Int32
    @NSManaged var entitlementsJSON: String?
    @NSManaged var isDefault: Bool

    static func fetchRequest() -> NSFetchRequest<CDCertificate> {
        NSFetchRequest<CDCertificate>(entityName: Entity.certificate)
    }
}

// MARK: - Repositories

@objc(CDSource)
final class CDSource: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var url: String
    @NSManaged var identifier: String?
    @NSManaged var name: String?
    @NSManaged var subtitle: String?
    @NSManaged var summary: String?
    @NSManaged var iconURL: String?
    @NSManaged var headerURL: String?
    @NSManaged var website: String?
    @NSManaged var tintColor: String?
    @NSManaged var isNSFW: Bool
    @NSManaged var lastRefreshed: Date?
    @NSManaged var sortIndex: Int32
    @NSManaged var featuredJSON: String?
    @NSManaged var etag: String?
    @NSManaged var lastModified: String?
    @NSManaged var parserGeneration: Int32
    @NSManaged var apps: NSSet?
    @NSManaged var news: NSSet?

    static func fetchRequest() -> NSFetchRequest<CDSource> {
        NSFetchRequest<CDSource>(entityName: Entity.source)
    }
}

@objc(CDStoreApp)
final class CDStoreApp: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var bundleIdentifier: String
    @NSManaged var name: String
    @NSManaged var developerName: String?
    @NSManaged var subtitle: String?
    @NSManaged var localizedDescription: String?
    @NSManaged var iconURL: String?
    @NSManaged var tintColor: String?
    @NSManaged var category: String?
    @NSManaged var screenshotsJSON: String?
    @NSManaged var permissionsJSON: String?
    @NSManaged var isPatreonGated: Bool
    @NSManaged var source: CDSource?
    @NSManaged var versions: NSSet?

    static func fetchRequest() -> NSFetchRequest<CDStoreApp> {
        NSFetchRequest<CDStoreApp>(entityName: Entity.storeApp)
    }
}

@objc(CDAppVersion)
final class CDAppVersion: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var version: String
    @NSManaged var buildVersion: String?
    @NSManaged var marketingVersion: String?
    @NSManaged var date: Date?
    @NSManaged var localizedDescription: String?
    @NSManaged var downloadURL: String
    @NSManaged var size: Int64
    @NSManaged var minOSVersion: String?
    @NSManaged var maxOSVersion: String?
    @NSManaged var sortIndex: Int32
    @NSManaged var app: CDStoreApp?

    static func fetchRequest() -> NSFetchRequest<CDAppVersion> {
        NSFetchRequest<CDAppVersion>(entityName: Entity.appVersion)
    }
}

@objc(CDNewsItem)
final class CDNewsItem: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var identifier: String
    @NSManaged var title: String
    @NSManaged var caption: String?
    @NSManaged var date: Date?
    @NSManaged var tintColor: String?
    @NSManaged var imageURL: String?
    @NSManaged var url: String?
    @NSManaged var appID: String?
    @NSManaged var source: CDSource?

    static func fetchRequest() -> NSFetchRequest<CDNewsItem> {
        NSFetchRequest<CDNewsItem>(entityName: Entity.newsItem)
    }
}

// MARK: - Library and installs

enum LibraryItemKind: String {
    case unsigned
    case signed
}

@objc(CDLibraryItem)
final class CDLibraryItem: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var displayName: String
    @NSManaged var bundleIdentifier: String?
    @NSManaged var version: String?
    /// Raw value of `LibraryItemKind`.
    @NSManaged var kind: String
    /// Filename inside `Paths.originals` or `Paths.signed`, per `kind`.
    @NSManaged var fileName: String
    @NSManaged var fileSize: Int64
    @NSManaged var createdAt: Date
    @NSManaged var sourceName: String?
    /// The repository's own name for the listing this was downloaded from,
    /// which is the only thing distinguishing two mods that share a bundle
    /// identifier. Nil for a file the user picked out of Files, and for
    /// anything imported before this was recorded.
    ///
    /// Stored under its original attribute name, `sourceAppBundleID` - the
    /// model is built in code, so there is no .momd for Core Data to migrate
    /// *from*, and renaming an attribute changes the entity's version hash.
    /// Without a source model to infer a mapping against, that hash mismatch
    /// fails `loadPersistentStores` outright and falls through to
    /// `CoreDataStack.destroyStore()`, which deletes every certificate,
    /// repository, Library and install row on the device. Keeping the on-disk
    /// name unchanged and renaming only this accessor avoids that for anyone
    /// who already has a store built from before this field existed.
    @NSManaged private var sourceAppBundleID: String?

    var sourceAppName: String? {
        get { sourceAppBundleID }
        set { sourceAppBundleID = newValue }
    }
    /// For a signed item, the unsigned original it came from.
    @NSManaged var originalItemID: UUID?
    @NSManaged var certificateID: UUID?
    @NSManaged var optionsJSON: String?
    @NSManaged var iconFileName: String?

    static func fetchRequest() -> NSFetchRequest<CDLibraryItem> {
        NSFetchRequest<CDLibraryItem>(entityName: Entity.libraryItem)
    }

    var itemKind: LibraryItemKind {
        get { LibraryItemKind(rawValue: kind) ?? .unsigned }
        set { kind = newValue.rawValue }
    }

    var fileURL: URL {
        switch itemKind {
        case .unsigned: return Paths.originals.appendingPathComponent(fileName)
        case .signed:   return Paths.signed.appendingPathComponent(fileName)
        }
    }
}

@objc(CDInstalledApp)
final class CDInstalledApp: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var bundleIdentifier: String
    @NSManaged var displayName: String
    @NSManaged var version: String?
    @NSManaged var installedAt: Date
    @NSManaged var sourceName: String?
    @NSManaged var certificateID: UUID?
    @NSManaged var libraryItemID: UUID?
    @NSManaged var iconFileName: String?
    @NSManaged var confirmedAt: Date?
    @NSManaged var firstInstalledAt: Date?

    static func fetchRequest() -> NSFetchRequest<CDInstalledApp> {
        NSFetchRequest<CDInstalledApp>(entityName: Entity.installed)
    }
}
