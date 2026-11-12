//
//  IPAMutator.swift
//  Rubidium
//
//  Pre-sign edits to an extracted .app bundle.
//
//  Everything here MUST run before zsign: the code signature covers Info.plist
//  and every resource, so mutating the bundle afterwards invalidates it and the
//  app fails to launch with a vague "damaged" error.
//
//  Only options with no native zsign flag live here. Anything zsign can do
//  itself is passed through as a flag instead - see SigningOptions.
//

import Foundation

/// One applied change, surfaced in the signing log and in dry-run output.
struct MutationRecord: Identifiable, Hashable, Sendable {
    let id = UUID()
    let summary: String
    let detail: String?

    static func == (lhs: MutationRecord, rhs: MutationRecord) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum IPAMutatorError: LocalizedError {
    case infoPlistMissing(URL)
    case infoPlistUnreadable(URL, underlying: Error?)
    case infoPlistNotADictionary(URL)

    var errorDescription: String? {
        switch self {
        case .infoPlistMissing(let url):
            return "No Info.plist found in \(url.lastPathComponent). The IPA may be malformed."
        case .infoPlistUnreadable(let url, let underlying):
            let reason = underlying.map { ": \($0.localizedDescription)" } ?? ""
            return "Could not read Info.plist in \(url.lastPathComponent)\(reason)"
        case .infoPlistNotADictionary(let url):
            return "Info.plist in \(url.lastPathComponent) is not a dictionary."
        }
    }
}

struct IPAMutator {

    let appDirectory: URL
    let options: SigningOptions

    /// ElleKit dylib to swap in, resolved from the tweak library by the caller.
    /// nil when the option is off or no ElleKit has been imported.
    let elleKit: URL?

    /// Random token shared by bundle-ID and display-name randomisation so the
    /// two stay recognisably paired.
    let randomToken: String

    init(appDirectory: URL, options: SigningOptions, elleKit: URL? = nil) {
        self.appDirectory = appDirectory
        self.options = options
        self.elleKit = elleKit
        self.randomToken = Self.makeRandomToken()
    }

    // MARK: - Resolved identity

    /// Bundle ID after randomisation, or nil to leave zsign's input untouched.
    ///
    /// Nil for a rename that is not a rename. The sign sheet now shows the
    /// app's own identifier rather than one bent to fit the profile, so the
    /// common case is a field whose value equals what is already in the
    /// bundle; passing that to zsign as `-b` makes it walk the app rewriting
    /// every extension and plugin identifier to match the one they already
    /// have. Callers fall back to the original identifier when this is nil.
    func resolvedBundleIdentifier(originalBundleID: String?) -> String? {
        let base = options.bundleIdentifier ?? originalBundleID
        guard let base, !base.isEmpty else { return options.bundleIdentifier }

        if options.randomizeBundleIdentifier { return "\(base).\(randomToken)" }

        guard let requested = options.bundleIdentifier,
              requested != originalBundleID else { return nil }
        return requested
    }

    func resolvedDisplayName(originalName: String?) -> String? {
        let base = options.displayName ?? originalName
        guard options.randomizeDisplayName, let base, !base.isEmpty else { return options.displayName }
        return "\(base) \(randomToken.prefix(4))"
    }

    // MARK: - Apply

    /// Applies every non-native option. Returns what changed.
    @discardableResult
    func apply() throws -> [MutationRecord] {
        var records: [MutationRecord] = []

        try mutateInfoPlist(&records)
        try repairExecutablePermissions(&records)

        if options.forceLocalize {
            try stripLocalizations(&records)
        }

        if options.removeMetadataJunk {
            removeMetadataJunk(&records)
        }

        if options.replaceSubstrateWithElleKit {
            records += ElleKitSwapper.swap(in: appDirectory, elleKit: elleKit)
        }

        removeNamedBundles(&records)

        return records
    }

    /// Deletes the frameworks and plug-ins picked out by name.
    ///
    /// Straight directory removal, before zsign runs: anything left in
    /// `Frameworks/` or `PlugIns/` is code zsign would otherwise have to sign,
    /// and an extension needing a profile of its own is a common reason a sign
    /// that should work does not.
    private func removeNamedBundles(_ records: inout [MutationRecord]) {
        let jobs = [("Frameworks", options.removedFrameworkNames, "framework"),
                    ("PlugIns", options.removedPlugInNames, "plug-in")]

        for (directory, names, noun) in jobs {
            let container = appDirectory.appendingPathComponent(directory, isDirectory: true)
            for name in names where !name.isEmpty {
                let target = container.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: target.path),
                      (try? FileManager.default.removeItem(at: target)) != nil
                else { continue }
                records.append(MutationRecord(summary: "Removed \(noun) \(name)",
                                              detail: "\(directory)/\(name)"))
            }
        }
    }

    // MARK: - Info.plist

    private func mutateInfoPlist(_ records: inout [MutationRecord]) throws {
        let plistURL = appDirectory.appendingPathComponent("Info.plist")

        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            throw IPAMutatorError.infoPlistMissing(appDirectory)
        }

        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            throw IPAMutatorError.infoPlistUnreadable(appDirectory, underlying: error)
        }

        var format = PropertyListSerialization.PropertyListFormat.xml
        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: data,
                                                                options: [],
                                                                format: &format)
        } catch {
            throw IPAMutatorError.infoPlistUnreadable(appDirectory, underlying: error)
        }

        guard var plist = parsed as? [String: Any] else {
            throw IPAMutatorError.infoPlistNotADictionary(appDirectory)
        }

        var changed = false

        func set(_ key: String, _ value: Any, _ summary: String, detail: String? = nil) {
            plist[key] = value
            records.append(MutationRecord(summary: summary, detail: detail))
            changed = true
        }

        func remove(_ key: String, _ summary: String, detail: String? = nil) {
            guard plist[key] != nil else { return }
            plist.removeValue(forKey: key)
            records.append(MutationRecord(summary: summary, detail: detail))
            changed = true
        }

        if options.enableProMotion {
            set("CADisableMinimumFrameDurationOnPhone", true,
                "Enabled ProMotion",
                detail: "CADisableMinimumFrameDurationOnPhone = true")
        }

        if options.enableGameMode {
            set("GCSupportsGameMode", true,
                "Enabled Game Mode",
                detail: "GCSupportsGameMode = true")
        }

        if options.enableIPadFullscreen {
            set("UIRequiresFullScreen", true,
                "Forced iPad fullscreen",
                detail: "UIRequiresFullScreen = true (disables Split View and Slide Over)")
        }

        if options.enableLiquidGlass {
            // The key exists only to opt *out*. Removing it restores the default,
            // which is Liquid Glass - but only for a binary built against the
            // iOS 26 SDK. On anything older this is a no-op, by design.
            if plist["UIDesignRequiresCompatibility"] != nil {
                remove("UIDesignRequiresCompatibility",
                       "Enabled Liquid Glass",
                       detail: "Removed UIDesignRequiresCompatibility")
            } else {
                records.append(MutationRecord(
                    summary: "Liquid Glass: no change needed",
                    detail: "The app does not opt out of Liquid Glass. If it still renders "
                          + "with the old design, it was not built against the iOS 26 SDK "
                          + "and this option cannot change that."))
            }
        }

        if let style = options.forcedInterfaceStyle {
            set("UIUserInterfaceStyle", style.rawValue,
                "Forced \(style.rawValue.lowercased()) appearance",
                detail: "UIUserInterfaceStyle = \(style.rawValue)")
        }

        if options.removeURLSchemes {
            remove("CFBundleURLTypes",
                   "Removed URL schemes",
                   detail: "The app no longer claims any custom URL scheme.")
        }

        if options.removeDeviceCapabilities {
            remove("UIRequiredDeviceCapabilities", "Removed required device capabilities")
        }

        if options.removeATSRestrictions {
            set("NSAppTransportSecurity", ["NSAllowsArbitraryLoads": true],
                "Disabled App Transport Security",
                detail: "NSAllowsArbitraryLoads = true - the app may now use plain HTTP.")
        }

        // After the scheme options above, so a stripped Info.plist still gets
        // it: this is how Rubidium later tells the app is installed. See
        // DetectionMarker.
        if let original = plist["CFBundleIdentifier"] as? String {
            let finalID = resolvedBundleIdentifier(originalBundleID: original) ?? original
            // A dry run produces no app, so it must not reserve a slot.
            let marker = options.dryRun
                ? DetectionMarker.previewScheme(for: finalID)
                : DetectionMarker.scheme(for: finalID)
            var types = plist["CFBundleURLTypes"] as? [[String: Any]] ?? []
            types.append(["CFBundleURLName": "app.rubidium.marker",
                          "CFBundleURLSchemes": [marker]])
            plist["CFBundleURLTypes"] = types
            changed = true
            records.append(MutationRecord(summary: "Added install marker",
                                          detail: "URL scheme \(marker)://, so Rubidium can tell this app is installed."))
        }

        for key in options.removedPlistKeys {
            let trimmed = key.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            remove(trimmed, "Removed \(trimmed)")
        }

        // Applied last so an explicit override always beats a toggle that
        // touches the same key.
        for override in options.plistOverrides where override.isComplete {
            let key = override.key.trimmingCharacters(in: .whitespaces)
            guard let value = override.plistValue else {
                records.append(MutationRecord(
                    summary: "Skipped \(key)",
                    detail: "\"\(override.value)\" is not a valid \(override.type.rawValue)."))
                continue
            }
            set(key, value, "Set \(key)", detail: "\(key) = \(override.value) "
                                                + "(\(override.type.rawValue))")
        }

        guard changed else { return }

        // Info.plist inside an IPA is normally binary; keep whatever format it
        // arrived in rather than rewriting it as XML.
        let output = try PropertyListSerialization.data(fromPropertyList: plist,
                                                        format: format,
                                                        options: 0)
        try output.write(to: plistURL, options: .atomic)
    }

    // MARK: - Permissions

    /// Restores the executable bit on Mach-O files.
    ///
    /// Zip archives written on Windows carry no Unix mode, so extraction leaves
    /// binaries at 0644 and the signed app crashes on launch. Cheap to fix, and
    /// invisible until it bites.
    private func repairExecutablePermissions(_ records: inout [MutationRecord]) throws {
        let fm = FileManager.default
        var repaired: [String] = []

        var candidates: [URL] = []
        if let main = MachOScanner.mainExecutable(of: appDirectory) {
            candidates.append(main)
        }

        if let enumerator = fm.enumerator(at: appDirectory,
                                          includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator {
                let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
                guard isRegular == true else { continue }
                if url.pathExtension == "dylib" || MachOScanner.isMachO(at: url) {
                    candidates.append(url)
                }
            }
        }

        for url in Set(candidates.map(\.path)).sorted() {
            guard let attributes = try? fm.attributesOfItem(atPath: url),
                  let permissions = attributes[.posixPermissions] as? NSNumber else { continue }

            let mode = permissions.uint16Value
            guard mode & 0o111 == 0 else { continue }

            try? fm.setAttributes([.posixPermissions: NSNumber(value: mode | 0o755)],
                                  ofItemAtPath: url)
            repaired.append(URL(fileURLWithPath: url).lastPathComponent)
        }

        if !repaired.isEmpty {
            records.append(MutationRecord(
                summary: "Restored executable permissions on \(repaired.count) binaries",
                detail: repaired.joined(separator: ", ")))
        }
    }

    // MARK: - Hygiene

    /// Deletes artefacts that mean nothing in a re-signed app.
    ///
    /// `SC_Info/` holds the App Store's FairPlay metadata and is dead weight the
    /// moment the app is re-signed; `.dSYM` bundles are debug symbols; the rest
    /// is filesystem litter picked up on the way through a desktop.
    private func removeMetadataJunk(_ records: inout [MutationRecord]) {
        let fm = FileManager.default
        let names: Set<String> = ["SC_Info", ".DS_Store", "__MACOSX", "iTunesMetadata.plist"]

        guard let enumerator = fm.enumerator(at: appDirectory, includingPropertiesForKeys: nil)
        else { return }

        // Collected first, deleted after: removing entries while enumerating
        // them is undefined.
        var doomed: [URL] = []
        for case let url as URL in enumerator {
            if names.contains(url.lastPathComponent) || url.pathExtension == "dSYM" {
                doomed.append(url)
                enumerator.skipDescendants()
            }
        }

        var removed: [String] = []
        var reclaimed: Int64 = 0
        for url in doomed {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory
            reclaimed += isDirectory == true
                ? Paths.sizeOfDirectory(url)
                : Int64((try? fm.attributesOfItem(atPath: url.path))
                    .flatMap { ($0[.size] as? NSNumber)?.int64Value } ?? 0)

            guard (try? fm.removeItem(at: url)) != nil else { continue }
            removed.append(url.lastPathComponent)
        }

        guard !removed.isEmpty else { return }
        records.append(MutationRecord(
            summary: "Removed \(removed.count) metadata "
                   + "\(removed.count == 1 ? "item" : "items")",
            detail: "\(Set(removed).sorted().joined(separator: ", ")) - "
                  + ByteCountFormatter.string(fromByteCount: reclaimed, countStyle: .file)
                  + " reclaimed"))
    }

    // MARK: - Localisation

    /// Deletes every `.lproj` except the development region (falling back to
    /// English, then Base). Shrinks the IPA and pins the UI to one language.
    private func stripLocalizations(_ records: inout [MutationRecord]) throws {
        let fm = FileManager.default

        let developmentRegion = (MachOScanner.readInfoPlist(in: appDirectory)?["CFBundleDevelopmentRegion"]
            as? String) ?? "en"

        let keep: Set<String> = [
            "\(developmentRegion).lproj",
            "Base.lproj",
            "en.lproj"
        ]

        // Recursive: `.lproj` directories live inside `Frameworks/`,
        // `PlugIns/` and other nested bundles too, not just at the app's own
        // top level. A non-recursive scan left those behind, so both this
        // option's documentation ("Deletes every `.lproj` except the
        // development region") and this method's former shallow listing
        // overstated what actually happened - the size reduction was a
        // fraction of what was claimed and framework strings could still
        // display in another language.
        guard let enumerator = fm.enumerator(at: appDirectory,
                                             includingPropertiesForKeys: [.isDirectoryKey])
        else { return }

        var doomed: [URL] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "lproj" else { continue }
            guard !keep.contains(url.lastPathComponent) else { continue }
            doomed.append(url)
            // The contents of a doomed .lproj are doomed with it; no reason
            // to keep walking inside one.
            enumerator.skipDescendants()
        }

        var removed: [String] = []
        for url in doomed {
            guard (try? fm.removeItem(at: url)) != nil else { continue }
            removed.append(url.lastPathComponent)
        }

        if !removed.isEmpty {
            records.append(MutationRecord(
                summary: "Removed \(removed.count) localizations",
                detail: "Kept \(developmentRegion); removed \(Set(removed).sorted().joined(separator: ", "))"))
        }
    }

    // MARK: - Random token

    private static func makeRandomToken() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<8).map { _ in alphabet.randomElement()! })
    }
}
