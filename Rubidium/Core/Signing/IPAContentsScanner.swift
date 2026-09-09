//
//  IPAContentsScanner.swift
//  Rubidium
//
//  What is actually inside an IPA, before anything is signed.
//
//  The signing pipeline already extracts and scans an archive on its way to
//  zsign, but the screens that let a person choose what to strip out run long
//  before that - they need the same list while the app is still a file in the
//  Library. So the extract-and-scan half is lifted out here, and the result is
//  cached per archive: two screens read the same list, and reopening one does
//  not unzip a hundred megabytes a second time.
//

import Foundation

/// What one extraction turns up: the nested bundles on disk, and the dylibs
/// the main executable asks for. They answer different questions and both
/// screens that ask them would otherwise unzip the same archive twice.
struct IPAContents: Sendable {
    var bundles: [MachOBundle] = []
    var loadedDylibs: [String] = []

    var frameworks: [MachOBundle] { bundles.filter { $0.kind == .framework } }
    var plugIns: [MachOBundle] { bundles.filter { $0.kind == .appExtension } }
}

actor IPAContentsScanner {

    static let shared = IPAContentsScanner()

    private var cache: [URL: IPAContents] = [:]
    private var inFlight: [URL: Task<IPAContents, Error>] = [:]

    private init() {}

    enum ScanError: LocalizedError {
        case noPayload
        case noAppBundle

        var errorDescription: String? {
            switch self {
            case .noPayload:   return "The archive has no Payload folder. It may not be a valid IPA."
            case .noAppBundle: return "No .app bundle was found inside Payload."
            }
        }
    }

    /// Every nested bundle in the archive, extracting it first if needed.
    ///
    /// Coalesced per URL: both browsers can ask at once during a push and only
    /// one extraction runs.
    func contents(of ipa: URL) async throws -> IPAContents {
        if let cached = cache[ipa] { return cached }
        if let existing = inFlight[ipa] { return try await existing.value }

        let task = Task<IPAContents, Error> {
            try await Self.extractAndScan(ipa)
        }
        inFlight[ipa] = task

        defer { inFlight[ipa] = nil }
        let result = try await task.value
        cache[ipa] = result
        return result
    }

    /// Forgets an archive, for when it has been re-imported or deleted.
    func forget(_ ipa: URL) {
        cache[ipa] = nil
    }

    private static func extractAndScan(_ ipa: URL) async throws -> IPAContents {
        let scratch = Paths.makeScratchDirectory(name: "inspect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // The progress callback's Bool is "keep going"; there is nothing to
        // cancel here, so it always says yes.
        try await ZsignBridge.unzip(archive: ipa, into: scratch) { _, _ in true }

        let payload = scratch.appendingPathComponent("Payload", isDirectory: true)
        guard FileManager.default.fileExists(atPath: payload.path) else {
            throw ScanError.noPayload
        }

        let entries = try FileManager.default.contentsOfDirectory(
            at: payload, includingPropertiesForKeys: nil)
        guard let app = entries.first(where: { $0.pathExtension == "app" }) else {
            throw ScanError.noAppBundle
        }

        // Both reads happen before the scratch directory is torn down: the
        // dylib names come out of the executable itself, which does not
        // survive the `defer` above.
        let executable = MachOScanner.readInfoPlist(in: app)?["CFBundleExecutable"] as? String
        let dylibs = executable.map {
            MachODylibReader.loadedDylibs(ofExecutableAt: app.appendingPathComponent($0))
        } ?? []

        return IPAContents(bundles: MachOScanner.scan(appDirectory: app),
                           loadedDylibs: dylibs)
    }
}
