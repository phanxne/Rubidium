//
//  SigningService.swift
//  Rubidium
//
//  Orchestrates one signing run:
//
//      extract -> inspect -> mutate -> zsign -> package
//
//  The zsign call is the only step that can fail for reasons the user must act
//  on (expired profile, entitlement mismatch, wrong certificate), so its full
//  output is always attached to the error rather than summarised away.
//

import Foundation

// MARK: - Stages

enum SignStage: String, CaseIterable, Sendable {
    case preparing  = "Preparing"
    case extracting = "Extracting"
    case inspecting = "Inspecting"
    case mutating   = "Applying options"
    case signing    = "Signing"
    case packaging  = "Packaging"
    case finished   = "Finished"

    /// Share of total progress, roughly proportional to real time on a large IPA.
    var progressRange: ClosedRange<Double> {
        switch self {
        case .preparing:  return 0.00...0.02
        case .extracting: return 0.02...0.30
        case .inspecting: return 0.30...0.34
        case .mutating:   return 0.34...0.38
        case .signing:    return 0.38...0.80
        case .packaging:  return 0.80...1.00
        case .finished:   return 1.00...1.00
        }
    }
}

struct SignProgress: Sendable {
    let stage: SignStage
    /// Overall completion, 0-1.
    let fraction: Double
    /// What is happening right now, e.g. the file being extracted.
    let detail: String
}

// MARK: - Inputs and outputs

/// The signing material for one run. Held in memory only for the duration of
/// the sign; the identity and its password come from the Keychain.
struct CertificateMaterial: Sendable {
    let displayName: String
    /// The identity file zsign is given as `-k`: a p12, a PEM bundle or a bare
    /// private key, exactly as the user imported it.
    let keyData: Data
    let keyFileExtension: String
    /// DER certificate for zsign's `-c`. `nil` when the identity arrived without
    /// one, in which case zsign takes the matching certificate out of the
    /// provisioning profile instead.
    let certificateDER: Data?
    let password: String
    let profileData: Data
}

struct SigningRequest: Sendable {
    let inputIPA: URL
    let outputIPA: URL
    let certificate: CertificateMaterial
    var options: SigningOptions

    /// Dylibs to inject, already resolved from `options.injectedTweakIDs`.
    ///
    /// Resolution happens on the caller's side because the tweak library is
    /// main-actor state and this service is not: passing URLs keeps the actor
    /// boundary clean and makes the request fully self-describing.
    var injectedDylibs: [URL] = []

    /// ElleKit dylib for the substrate swap, when that option is on.
    var elleKit: URL?
}

struct SigningResult: Sendable {
    let outputIPA: URL?
    let bundles: [MachOBundle]
    let mutations: [MutationRecord]
    let logText: String
    let resolvedBundleIdentifier: String?
    let originalBundleIdentifier: String?
    let displayName: String?
    let version: String?
    let duration: TimeInterval
    let wasDryRun: Bool
}

enum SigningError: LocalizedError {
    case payloadNotFound
    case appBundleNotFound
    case multipleAppBundles
    case cancelled
    case tweakMissing(String)
    case outputMissing

    var errorDescription: String? {
        switch self {
        case .payloadNotFound:
            return "The archive has no Payload folder. It may not be a valid IPA."
        case .appBundleNotFound:
            return "No .app bundle was found inside Payload."
        case .multipleAppBundles:
            return "Payload contains more than one .app bundle. This is not a valid single-app IPA."
        case .cancelled:
            return "Signing was cancelled."
        case .tweakMissing(let name):
            return "The tweak \(name) is no longer on disk. Re-import it in Settings › Tweaks, "
                 + "or remove it from this app's signing options."
        case .outputMissing:
            return "Signing reported success but produced no output file."
        }
    }
}

// MARK: - Service

/// Lets a `@Sendable` closure read a cancellation that arrives from
/// `withTaskCancellationHandler`, which runs on a different thread from the
/// archive callbacks that poll it.
private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock(); value = true; lock.unlock()
    }
}

actor SigningService {

    static let shared = SigningService()

    private init() {}

    /// Runs the full pipeline. `progress` is called on an arbitrary thread.
    ///
    /// `isCancelled`, when given, is polled at every stage boundary and inside
    /// the extract/package archive callbacks, so a trip during those stages
    /// stops the run within a fraction of a second. The zsign call itself has
    /// no such checkpoint - it is one blocking C call with no progress hook -
    /// so a trip during `.signing` is caught the moment that call returns,
    /// before the result is packaged or handed back. Late, but never a lie
    /// about having interrupted it.
    ///
    /// Cancelling the calling task counts as a trip too, so callers that only
    /// cancel their `Task` (the install queue, a background-task expiry) stop
    /// the run the same way as one that passes `isCancelled`.
    func sign(_ request: SigningRequest,
              onLogLine: (@Sendable (String) -> Void)? = nil,
              isCancelled: (@Sendable () -> Bool)? = nil,
              progress: @escaping @Sendable (SignProgress) -> Void) async throws -> SigningResult {

        let flag = CancellationFlag()
        let tripped: @Sendable () -> Bool = { flag.isSet || isCancelled?() == true }

        return try await withTaskCancellationHandler {
            try await runPipeline(request, onLogLine: onLogLine, isCancelled: tripped, progress: progress)
        } onCancel: {
            flag.set()
        }
    }

    private func runPipeline(_ request: SigningRequest,
                             onLogLine: (@Sendable (String) -> Void)?,
                             isCancelled: (@Sendable () -> Bool)?,
                             progress: @escaping @Sendable (SignProgress) -> Void) async throws -> SigningResult {

        let started = Date()
        let scratch = Paths.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Undo what a run that did not finish leaves behind: a half-written
        // output IPA, and an install-marker slot reserved for an app that was
        // never produced.
        var completed = false
        var outputStarted = false
        var reservedMarkerID: String?
        defer {
            if !completed {
                if outputStarted { try? FileManager.default.removeItem(at: request.outputIPA) }
                if let id = reservedMarkerID { DetectionMarker.release(id) }
            }
        }

        func checkCancellation() throws {
            if isCancelled?() == true { throw SigningError.cancelled }
        }

        func report(_ stage: SignStage, _ within: Double, _ detail: String) {
            let range = stage.progressRange
            let fraction = range.lowerBound + (range.upperBound - range.lowerBound) * within
            progress(SignProgress(stage: stage, fraction: fraction, detail: detail))
        }

        // ------------------------------------------------------------------
        // 1. Prepare
        // ------------------------------------------------------------------
        report(.preparing, 0, "Setting up")

        let extractRoot = scratch.appendingPathComponent("extract", isDirectory: true)
        let materialDir = scratch.appendingPathComponent("material", isDirectory: true)
        try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: materialDir, withIntermediateDirectories: true)

        // zsign takes file paths, so the certificate has to touch the disk. It
        // lands in the scratch directory, which is removed on every exit path,
        // and never in a location the user or another app can reach.
        let keyURL = materialDir
            .appendingPathComponent("identity.\(request.certificate.keyFileExtension)")
        let profileURL = materialDir.appendingPathComponent("profile.mobileprovision")
        try request.certificate.keyData.write(to: keyURL, options: .completeFileProtection)
        try request.certificate.profileData.write(to: profileURL, options: .completeFileProtection)

        // Only staged when the identity brought its own certificate. Without it
        // zsign pairs the key against the profile's DeveloperCertificates, which
        // is why a bare private key is a complete import.
        var certificateURL: URL?
        if let der = request.certificate.certificateDER {
            let url = materialDir.appendingPathComponent("certificate.cer")
            try der.write(to: url, options: .completeFileProtection)
            certificateURL = url
        }

        // ------------------------------------------------------------------
        // 2. Extract
        // ------------------------------------------------------------------
        report(.extracting, 0, "Reading \(request.inputIPA.lastPathComponent)")

        do {
            try await ZsignBridge.unzip(archive: request.inputIPA, into: extractRoot) { fraction, entry in
                report(.extracting, fraction, URL(fileURLWithPath: entry).lastPathComponent)
                return isCancelled?() != true
            }
        } catch {
            // A trip mid-extract aborts inside the C layer, which surfaces as
            // an archive error rather than the cancellation that caused it.
            // The flag is the more honest reason.
            try checkCancellation()
            throw error
        }

        let payload = extractRoot.appendingPathComponent("Payload", isDirectory: true)
        guard FileManager.default.fileExists(atPath: payload.path) else {
            throw SigningError.payloadNotFound
        }

        let appDirectory = try Self.locateAppBundle(in: payload)

        // ------------------------------------------------------------------
        // 3. Inspect
        // ------------------------------------------------------------------
        try checkCancellation()
        report(.inspecting, 0, "Scanning nested bundles")

        let bundles = MachOScanner.scan(appDirectory: appDirectory)
        let info = MachOScanner.readInfoPlist(in: appDirectory)
        let originalBundleID = info?["CFBundleIdentifier"] as? String
        let originalName = (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
        let version = info?["CFBundleShortVersionString"] as? String

        onLogLine?("Found \(bundles.count) signable bundle(s):")
        for bundle in bundles {
            let indent = String(repeating: "  ", count: bundle.depth)
            onLogLine?("  \(indent)[\(bundle.kind.rawValue)] \(bundle.name)")
        }

        // ------------------------------------------------------------------
        // 4. Mutate
        // ------------------------------------------------------------------
        try checkCancellation()
        report(.mutating, 0, "Applying signing options")

        let mutator = IPAMutator(appDirectory: appDirectory,
                                 options: request.options,
                                 elleKit: request.elleKit)
        // apply() reserves a marker slot for real runs. Note whether this run
        // is the one that creates it, so a failure later on can give it back.
        if !request.options.dryRun,
           let markerID = mutator.resolvedBundleIdentifier(originalBundleID: originalBundleID)
                ?? originalBundleID,
           DetectionMarker.assignedSlot(for: markerID) == nil {
            reservedMarkerID = markerID
        }
        let mutations = try mutator.apply()
        for record in mutations {
            onLogLine?("• \(record.summary)")
            if let detail = record.detail { onLogLine?("    \(detail)") }
        }

        let resolvedBundleID = mutator.resolvedBundleIdentifier(originalBundleID: originalBundleID)
        let resolvedName = mutator.resolvedDisplayName(originalName: originalName)

        // `version` above was read before zsign ever ran; when
        // `options.bundleVersion` is set it is passed as `-r`, which
        // overwrites CFBundleShortVersionString in the signed output, so the
        // inspected value stops describing the app that was actually
        // produced. Everything downstream - the OTA manifest's
        // bundle-version and `InstalledStore`'s own record - has to agree
        // with what was really written, or an update check ends up comparing
        // an installed app against a version it never had.
        let resolvedVersion = {
            let requested = request.options.bundleVersion?.trimmingCharacters(in: .whitespaces)
            return (requested?.isEmpty == false ? requested : nil) ?? version
        }()

        // A tweak whose file has gone missing must stop the run: zsign would
        // otherwise sign a perfectly valid app that simply does not have the
        // tweak in it, and nothing downstream would notice.
        let injectedDylibs = request.injectedDylibs
        for dylib in injectedDylibs where !FileManager.default.fileExists(atPath: dylib.path) {
            throw SigningError.tweakMissing(dylib.lastPathComponent)
        }
        for dylib in injectedDylibs {
            onLogLine?("• Injecting \(dylib.lastPathComponent)")
        }

        // ------------------------------------------------------------------
        // 5. Sign
        // ------------------------------------------------------------------
        try checkCancellation()
        let log = ZsignLog(onLine: onLogLine)

        if request.options.dryRun {
            onLogLine?("Dry run - stopping before signing. No output was produced.")
            report(.finished, 1, "Dry run complete")
            completed = true
            return SigningResult(outputIPA: nil,
                                 bundles: bundles,
                                 mutations: mutations,
                                 logText: log.text,
                                 resolvedBundleIdentifier: resolvedBundleID,
                                 originalBundleIdentifier: originalBundleID,
                                 displayName: resolvedName ?? originalName,
                                 version: resolvedVersion,
                                 duration: Date().timeIntervalSince(started),
                                 wasDryRun: true)
        }

        report(.signing, 0, "Signing \(appDirectory.lastPathComponent)")

        let arguments = request.options.zsignArguments(
            appDirectory: appDirectory,
            key: keyURL,
            certificate: certificateURL,
            password: request.certificate.password,
            profile: profileURL,
            resolvedBundleID: resolvedBundleID,
            resolvedDisplayName: resolvedName,
            injectedDylibs: injectedDylibs
        )

        onLogLine?("$ zsign \(request.options.redactedArguments(arguments).joined(separator: " "))")

        try await ZsignBridge.run(arguments: arguments, log: log)

        // zsign itself has no cancellation hook - this is the earliest point
        // a trip during `.signing` can be caught. The binary is already
        // signed on disk at this point; it is simply never packaged or
        // handed back, and the scratch directory holding it is removed on
        // exit like every other path through this function.
        try checkCancellation()

        // ------------------------------------------------------------------
        // 6. Package
        // ------------------------------------------------------------------
        report(.packaging, 0, "Building IPA")

        try? FileManager.default.removeItem(at: request.outputIPA)
        outputStarted = true
        try FileManager.default.createDirectory(
            at: request.outputIPA.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        // Zip the directory that CONTAINS Payload/, so the archive root is
        // Payload/ as an IPA requires.
        do {
            try await ZsignBridge.zip(directory: extractRoot,
                                      to: request.outputIPA,
                                      compressionLevel: request.options.compressionLevel) { fraction, entry in
                report(.packaging, fraction, URL(fileURLWithPath: entry).lastPathComponent)
                return isCancelled?() != true
            }
        } catch {
            try checkCancellation()
            throw error
        }

        guard FileManager.default.fileExists(atPath: request.outputIPA.path) else {
            throw SigningError.outputMissing
        }

        report(.finished, 1, "Done")

        completed = true
        return SigningResult(outputIPA: request.outputIPA,
                             bundles: bundles,
                             mutations: mutations,
                             logText: log.text,
                             resolvedBundleIdentifier: resolvedBundleID,
                             originalBundleIdentifier: originalBundleID,
                             displayName: resolvedName ?? originalName,
                             version: resolvedVersion,
                             duration: Date().timeIntervalSince(started),
                             wasDryRun: false)
    }

    // MARK: - Helpers

    /// Finds the single `.app` directly inside `Payload/`.
    ///
    /// `contentsOfDirectory`'s order is unspecified, so picking
    /// `entries.first(where:)` over more than one `.app` chose
    /// nondeterministically - a malformed IPA could sign a different bundle
    /// on two runs over the same file. Failing outright when there is more
    /// than one is the correct behaviour for what this method's own doc
    /// comment already claims: "the single `.app`."
    private static func locateAppBundle(in payload: URL) throws -> URL {
        let entries = try FileManager.default.contentsOfDirectory(
            at: payload,
            includingPropertiesForKeys: [.isDirectoryKey])

        let apps = entries.filter { $0.pathExtension == "app" }
        guard apps.count <= 1 else { throw SigningError.multipleAppBundles }
        guard let app = apps.first else {
            throw SigningError.appBundleNotFound
        }
        return app
    }
}
