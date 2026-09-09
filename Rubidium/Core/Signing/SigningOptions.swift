//
//  SigningOptions.swift
//  Rubidium
//
//  Every knob the signing pipeline exposes.
//
//  Options fall into two groups, and the distinction matters:
//
//    * Native   - a zsign command-line flag. Free to support.
//    * Mutation - an edit to Info.plist or the bundle that must happen BEFORE
//                 zsign runs, or the signature will not match the changed file.
//
//  Persisted as JSON (global defaults in Settings, per-app overrides alongside
//  the library item), so this type is Codable and every property has a default.
//

import Foundation

struct SigningOptions: Codable, Equatable, Sendable {

    // MARK: Identity  (native: -b, -n, -r)

    /// Bundle ID to write. `nil` keeps the IPA's original.
    ///
    /// Usually must be set: the imported IPA's bundle ID almost never matches
    /// the App ID in the user's provisioning profile.
    var bundleIdentifier: String?
    var displayName: String?
    var bundleVersion: String?

    /// Appends a random suffix to the bundle ID.
    ///
    /// "PPQ protection": Apple's Provisioning Profile Query can flag an app whose
    /// bundle ID collides with a real App Store listing. Randomising also lets the
    /// same app be installed twice side by side.
    var randomizeBundleIdentifier = false

    /// Appends the same random token to the display name, so two side-by-side
    /// installs are distinguishable on the home screen.
    var randomizeDisplayName = false

    // MARK: Entitlements  (native: -e)

    /// Custom entitlements plist. When nil, zsign uses the profile's entitlements
    /// wholesale - the configured default, and the highest-success-rate choice.
    var customEntitlementsPath: String?

    // MARK: Appearance  (native: -I / mutation)

    /// Replacement app icon (PNG).
    var replacementIconPath: String?

    /// Forces `UIUserInterfaceStyle`. nil leaves the app's own setting alone.
    var forcedInterfaceStyle: InterfaceStyle?

    enum InterfaceStyle: String, Codable, CaseIterable, Sendable {
        case light = "Light"
        case dark  = "Dark"
    }

    // MARK: Capability toggles

    /// `-S`: sets UIFileSharingEnabled and UISupportsDocumentBrowser, exposing
    /// the app's Documents folder in Files.
    var enableFileSharing = false

    /// `CADisableMinimumFrameDurationOnPhone` - unlocks >60Hz on ProMotion displays.
    var enableProMotion = false

    /// `GCSupportsGameMode`.
    var enableGameMode = false

    /// `UIRequiresFullScreen` - disables iPad multitasking/Slide Over.
    var enableIPadFullscreen = false

    /// Removes `UIDesignRequiresCompatibility`, opting the app into the iOS 26
    /// Liquid Glass design.
    ///
    /// Experimental, and a no-op for any app not already built against the
    /// iOS 26 SDK - the key only exists to opt *out*, so removing it cannot opt
    /// an older binary in.
    var enableLiquidGlass = false

    // MARK: Removal toggles

    /// `-R`: strips the embedded provisioning profile after signing.
    var removeProvisioningProfile = false

    /// Removes `CFBundleURLTypes`, so the app claims no URL schemes. Useful when
    /// two builds of the same app would otherwise fight over one scheme.
    var removeURLSchemes = false

    /// `-E`: removes PlugIns/ and Extensions/.
    var removeAppExtensions = false

    /// `-W`: removes a bundled watchOS app.
    var removeWatchApp = false

    /// `-U`: removes `UISupportedDevices`, which otherwise restricts install to
    /// an allow-list of device models.
    var removeSupportedDevices = false

    /// Removes `UIRequiredDeviceCapabilities`.
    var removeDeviceCapabilities = false

    /// Sets `NSAllowsArbitraryLoads`, disabling App Transport Security.
    var removeATSRestrictions = false

    // MARK: Bundle hygiene

    /// Deletes build and store artefacts that serve no purpose in a re-signed
    /// app: `SC_Info/` (App Store FairPlay metadata, meaningless once re-signed),
    /// `.DS_Store`, `__MACOSX/`, and `.dSYM` bundles.
    ///
    /// Shrinks the IPA and removes files that occasionally confuse the installer.
    var removeMetadataJunk = false

    // MARK: Plist power tools

    /// Arbitrary `Info.plist` keys to set, applied after every other plist edit
    /// so they always win.
    var plistOverrides: [PlistOverride] = []

    /// Arbitrary `Info.plist` keys to delete.
    var removedPlistKeys: [String] = []

    // MARK: Localisation

    /// Deletes every `.lproj` except the development region, forcing the app to
    /// display in one language. Also shrinks the IPA noticeably.
    var forceLocalize = false

    // MARK: Deployment target  (native: -M)

    /// Lowers or raises `MinimumOSVersion`. Lowering it can make an app install
    /// on an older OS, but does not make it *work* there.
    var minimumOSVersion: String?

    // MARK: Tweaks  (native: -l, -D, -w, -P)

    /// Tweaks from the library to inject, in load order.
    ///
    /// IDs rather than paths: options are persisted as global defaults and
    /// per-app overrides, and a path would break the moment a tweak was
    /// re-imported. `TweakStore` resolves these to dylibs at sign time.
    var injectedTweakIDs: [UUID] = []

    /// Dylib names to remove from the binary's load commands.
    var removedDylibNames: [String] = []

    /// Bundle names, as they appear in `Frameworks/`, to delete outright.
    ///
    /// Distinct from `removedDylibNames`, which edits load commands: a
    /// framework the app never links is dead weight in the archive, and
    /// deleting the directory is what removes it.
    var removedFrameworkNames: [String] = []

    /// Bundle names, as they appear in `PlugIns/`, to delete outright.
    ///
    /// `removeAppExtensions` is the blunt version of this and takes every
    /// extension at once; this picks them off individually, which is what a
    /// single unwanted appex demanding its own profile actually needs.
    var removedPlugInNames: [String] = []

    /// `-w`: inject as LC_LOAD_WEAK_DYLIB, so a missing dylib does not abort launch.
    var injectWeakly = false

    /// `-P`: also inject into app extensions.
    var injectIntoExtensions = false

    /// Replaces an embedded CydiaSubstrate binary with ElleKit's drop-in shim.
    /// Pure file replacement - no Mach-O editing involved.
    var replaceSubstrateWithElleKit = false

    // MARK: Signing mechanics

    /// `-a`: ad-hoc signature only. Produces an IPA that will not install on a
    /// stock device; useful only for inspecting the pipeline.
    var adhocSign = false

    /// `-2`: SHA256-only code directory.
    var sha256Only = false

    /// Output zip compression, 0-9. Higher is slower and smaller.
    var compressionLevel: Int = 6

    /// `-d`: zsign debug output.
    var verboseLogging = false

    // MARK: Flow control

    var installAfterSigning = true

    /// Deletes the *signed* output once installed. The original is retained
    /// separately for re-signing and is unaffected.
    var deleteSignedAfterInstall = false

    /// Runs every mutation and reports what would happen, without signing.
    var dryRun = false

    static let `default` = SigningOptions()
}

// MARK: - Decoding

extension SigningOptions {

    /// Decoded key by key instead of by the synthesized initialiser.
    ///
    /// Swift's synthesized `init(from:)` treats a non-optional property as a
    /// required key even when it carries a default, so adding one option here
    /// would make every defaults file, preset and per-app override written
    /// before it fail to decode - and a thrown error at that point silently
    /// resets the user's whole configuration. Reading each key through
    /// `decodeIfPresent` and falling back to the property's own default is what
    /// makes an older file, up to and including `{}`, still decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = SigningOptions()

        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try container.decodeIfPresent(T.self, forKey: key) ?? fallback
        }

        // Optionals decode straight through: absent and null mean the same
        // thing for these, which is "leave the IPA's own value alone".
        bundleIdentifier       = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        displayName            = try container.decodeIfPresent(String.self, forKey: .displayName)
        bundleVersion          = try container.decodeIfPresent(String.self, forKey: .bundleVersion)
        customEntitlementsPath = try container.decodeIfPresent(String.self, forKey: .customEntitlementsPath)
        replacementIconPath    = try container.decodeIfPresent(String.self, forKey: .replacementIconPath)
        forcedInterfaceStyle   = try container.decodeIfPresent(InterfaceStyle.self, forKey: .forcedInterfaceStyle)
        minimumOSVersion       = try container.decodeIfPresent(String.self, forKey: .minimumOSVersion)

        randomizeBundleIdentifier  = try value(.randomizeBundleIdentifier, fallback.randomizeBundleIdentifier)
        randomizeDisplayName       = try value(.randomizeDisplayName, fallback.randomizeDisplayName)

        enableFileSharing          = try value(.enableFileSharing, fallback.enableFileSharing)
        enableProMotion            = try value(.enableProMotion, fallback.enableProMotion)
        enableGameMode             = try value(.enableGameMode, fallback.enableGameMode)
        enableIPadFullscreen       = try value(.enableIPadFullscreen, fallback.enableIPadFullscreen)
        enableLiquidGlass          = try value(.enableLiquidGlass, fallback.enableLiquidGlass)

        removeProvisioningProfile  = try value(.removeProvisioningProfile, fallback.removeProvisioningProfile)
        removeURLSchemes           = try value(.removeURLSchemes, fallback.removeURLSchemes)
        removeAppExtensions        = try value(.removeAppExtensions, fallback.removeAppExtensions)
        removeWatchApp             = try value(.removeWatchApp, fallback.removeWatchApp)
        removeSupportedDevices     = try value(.removeSupportedDevices, fallback.removeSupportedDevices)
        removeDeviceCapabilities   = try value(.removeDeviceCapabilities, fallback.removeDeviceCapabilities)
        removeATSRestrictions      = try value(.removeATSRestrictions, fallback.removeATSRestrictions)
        removeMetadataJunk         = try value(.removeMetadataJunk, fallback.removeMetadataJunk)

        plistOverrides             = try value(.plistOverrides, fallback.plistOverrides)
        removedPlistKeys           = try value(.removedPlistKeys, fallback.removedPlistKeys)
        forceLocalize              = try value(.forceLocalize, fallback.forceLocalize)

        injectedTweakIDs           = try value(.injectedTweakIDs, fallback.injectedTweakIDs)
        removedDylibNames          = try value(.removedDylibNames, fallback.removedDylibNames)
        removedFrameworkNames      = try value(.removedFrameworkNames, fallback.removedFrameworkNames)
        removedPlugInNames         = try value(.removedPlugInNames, fallback.removedPlugInNames)
        injectWeakly               = try value(.injectWeakly, fallback.injectWeakly)
        injectIntoExtensions       = try value(.injectIntoExtensions, fallback.injectIntoExtensions)
        replaceSubstrateWithElleKit = try value(.replaceSubstrateWithElleKit, fallback.replaceSubstrateWithElleKit)

        adhocSign                  = try value(.adhocSign, fallback.adhocSign)
        sha256Only                 = try value(.sha256Only, fallback.sha256Only)
        compressionLevel           = try value(.compressionLevel, fallback.compressionLevel)
        verboseLogging             = try value(.verboseLogging, fallback.verboseLogging)

        installAfterSigning        = try value(.installAfterSigning, fallback.installAfterSigning)
        deleteSignedAfterInstall   = try value(.deleteSignedAfterInstall, fallback.deleteSignedAfterInstall)
        dryRun                     = try value(.dryRun, fallback.dryRun)
    }
}

// MARK: - Plist overrides

/// One arbitrary `Info.plist` edit.
///
/// The value is held as text and converted on application, because a plist
/// value's type is not inferable from what the user typed - "1" is a perfectly
/// good string, and `UIRequiresFullScreen` set to the *string* "true" is
/// silently ignored by iOS. Making the type explicit avoids that trap.
struct PlistOverride: Codable, Equatable, Identifiable, Sendable {

    enum ValueType: String, Codable, CaseIterable, Sendable {
        case string  = "String"
        case boolean = "Boolean"
        case integer = "Number"
    }

    var id = UUID()
    var key: String = ""
    var type: ValueType = .string
    var value: String = ""

    var isComplete: Bool { !key.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The typed value to write, or nil if the text does not parse as the
    /// declared type.
    var plistValue: Any? {
        switch type {
        case .string:
            return value
        case .boolean:
            switch value.lowercased() {
            case "true", "yes", "1":  return true
            case "false", "no", "0":  return false
            default:                  return nil
            }
        case .integer:
            return Int(value.trimmingCharacters(in: .whitespaces))
        }
    }
}

// MARK: - Summary

extension SigningOptions {

    /// Short labels for every non-default option, for the row that summarises a
    /// preset or an app's override without opening the editor.
    var activeSummary: [String] {
        var active: [String] = []

        // These four change what actually gets installed - a custom bundle
        // ID, a renamed app, a replacement icon, or entitlements other than
        // the profile's own - so a preset or override configuring them and
        // showing "Default" here was the most misleading case this summary
        // could produce.
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            active.append("Bundle ID: \(bundleIdentifier)")
        }
        if let displayName, !displayName.isEmpty { active.append("Name: \(displayName)") }
        if let customEntitlementsPath, !customEntitlementsPath.isEmpty {
            active.append("Custom entitlements")
        }
        if let replacementIconPath, !replacementIconPath.isEmpty { active.append("Custom icon") }

        if randomizeBundleIdentifier   { active.append("Random bundle ID") }
        if randomizeDisplayName        { active.append("Random name") }
        if enableFileSharing           { active.append("File sharing") }
        if enableProMotion             { active.append("ProMotion") }
        if enableGameMode              { active.append("Game Mode") }
        if enableIPadFullscreen        { active.append("iPad fullscreen") }
        if enableLiquidGlass           { active.append("Liquid Glass") }
        if removeProvisioningProfile   { active.append("No profile") }
        if removeURLSchemes            { active.append("No URL schemes") }
        if removeAppExtensions         { active.append("No extensions") }
        if removeWatchApp              { active.append("No watch app") }
        if removeSupportedDevices      { active.append("No device list") }
        if removeDeviceCapabilities    { active.append("No capabilities") }
        if removeATSRestrictions       { active.append("ATS off") }
        if removeMetadataJunk          { active.append("Cleaned") }
        if forceLocalize               { active.append("One language") }
        if replaceSubstrateWithElleKit { active.append("ElleKit") }
        if adhocSign                   { active.append("Ad-hoc") }
        if sha256Only                  { active.append("SHA256 only") }
        if dryRun                      { active.append("Dry run") }

        if let forcedInterfaceStyle    { active.append("\(forcedInterfaceStyle.rawValue) mode") }
        if let minimumOSVersion, !minimumOSVersion.isEmpty {
            active.append("Min iOS \(minimumOSVersion)")
        }
        if let bundleVersion, !bundleVersion.isEmpty {
            active.append("Version: \(bundleVersion)")
        }
        if !injectedTweakIDs.isEmpty {
            active.append("\(injectedTweakIDs.count) tweak"
                          + (injectedTweakIDs.count == 1 ? "" : "s"))
        }
        if injectWeakly && !injectedTweakIDs.isEmpty { active.append("Weak injection") }
        if injectIntoExtensions        { active.append("Inject into extensions") }
        if !removedDylibNames.isEmpty  { active.append("\(removedDylibNames.count) removed") }
        if !removedFrameworkNames.isEmpty {
            active.append("\(removedFrameworkNames.count) framework"
                          + (removedFrameworkNames.count == 1 ? "" : "s") + " deleted")
        }
        if !removedPlugInNames.isEmpty {
            active.append("\(removedPlugInNames.count) plug-in"
                          + (removedPlugInNames.count == 1 ? "" : "s") + " deleted")
        }
        if !plistOverrides.isEmpty     { active.append("\(plistOverrides.count) plist keys") }
        if !removedPlistKeys.isEmpty   { active.append("\(removedPlistKeys.count) keys removed") }

        return active
    }
}

// MARK: - Argument mapping

extension SigningOptions {

    /// Builds zsign's argv for a prepared `.app` directory.
    ///
    /// Only flags zsign implements natively appear here; everything else has
    /// already been applied by `IPAMutator` before this is called.
    ///
    /// - Parameters:
    ///   - appDirectory: the `.app` inside the extracted `Payload/`.
    ///   - key: identity file on disk (written to a temporary location) - a
    ///     p12, a PEM bundle or a bare private key.
    ///   - certificate: DER/PEM certificate on disk, when the identity did not
    ///     carry one. Omitted, zsign takes the certificate that pairs with the
    ///     key out of the provisioning profile.
    ///   - password: the password that unlocks `key`, or "" when it has none.
    ///   - profile: the `.mobileprovision` on disk.
    ///   - resolvedBundleID: bundle ID after randomisation has been applied.
    ///   - resolvedDisplayName: display name after randomisation has been applied.
    func zsignArguments(appDirectory: URL,
                        key: URL,
                        certificate: URL? = nil,
                        password: String,
                        profile: URL,
                        resolvedBundleID: String?,
                        resolvedDisplayName: String?,
                        injectedDylibs: [URL]) -> [String] {
        var arguments: [String] = []

        arguments += ["-k", key.path]
        if let certificate {
            arguments += ["-c", certificate.path]
        }
        arguments += ["-p", password]
        arguments += ["-m", profile.path]

        if let resolvedBundleID, !resolvedBundleID.isEmpty {
            arguments += ["-b", resolvedBundleID]
        }
        if let resolvedDisplayName, !resolvedDisplayName.isEmpty {
            arguments += ["-n", resolvedDisplayName]
        }
        if let bundleVersion, !bundleVersion.isEmpty {
            arguments += ["-r", bundleVersion]
        }
        if let customEntitlementsPath, !customEntitlementsPath.isEmpty {
            arguments += ["-e", customEntitlementsPath]
        }
        if let replacementIconPath, !replacementIconPath.isEmpty {
            arguments += ["-I", replacementIconPath]
        }
        if let minimumOSVersion, !minimumOSVersion.isEmpty {
            arguments += ["-M", minimumOSVersion]
        }

        for dylib in injectedDylibs {
            arguments += ["-l", dylib.path]
        }
        for name in removedDylibNames where !name.isEmpty {
            arguments += ["-D", name]
        }

        if injectWeakly && !injectedDylibs.isEmpty { arguments.append("-w") }
        if injectIntoExtensions                    { arguments.append("-P") }

        if enableFileSharing          { arguments.append("-S") }
        if removeProvisioningProfile  { arguments.append("-R") }
        if removeAppExtensions        { arguments.append("-E") }
        if removeWatchApp             { arguments.append("-W") }
        if removeSupportedDevices     { arguments.append("-U") }
        if adhocSign                  { arguments.append("-a") }
        if sha256Only                 { arguments.append("-2") }
        if verboseLogging             { arguments.append("-d") }

        // Sign in place. Rubidium packages the IPA itself so the archive layout,
        // compression level and permission bits stay under its control.
        arguments.append(appDirectory.path)

        return arguments
    }

    /// argv with the identity password replaced, for display in the log UI.
    func redactedArguments(_ arguments: [String]) -> [String] {
        var redacted = arguments
        if let index = redacted.firstIndex(of: "-p"), index + 1 < redacted.count {
            redacted[index + 1] = "••••••••"
        }
        return redacted
    }
}
