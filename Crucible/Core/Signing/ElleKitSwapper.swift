//
//  ElleKitSwapper.swift
//  Crucible
//
//  Replaces an embedded CydiaSubstrate with ElleKit.
//
//  Most tweaks link against CydiaSubstrate (MSHookFunction, %hook, and friends).
//  On a jailbroken device that library is supplied by the system; inside a
//  sideloaded app it has to travel with the bundle, and the copy that ships with
//  old tweaks is 32-bit-era and unsigned. ElleKit is a maintained, ABI-compatible
//  reimplementation, so swapping it in is a straight file replacement:
//
//      Frameworks/CydiaSubstrate.framework/CydiaSubstrate  <- ellekit.dylib bytes
//
//  The install name inside the Mach-O is not rewritten - it does not need to be.
//  The dependent tweak asks the loader for the path, and the path is what is
//  being replaced. No Mach-O structure is parsed or edited anywhere in this file.
//

import Foundation

enum ElleKitSwapper {

    /// Filenames that are, in practice, CydiaSubstrate under one of its aliases.
    private static let substrateNames: Set<String> = [
        "CydiaSubstrate",
        "CydiaSubstrate.dylib",
        "libsubstrate.dylib",
        "libsubstrate.0.dylib",
        "MobileSubstrate.dylib",
        "SubstrateLoader.dylib"
    ]

    /// Swaps every substrate copy in the bundle for `elleKit`.
    ///
    /// - Returns: records describing what was replaced, or a single record
    ///   explaining why nothing was.
    static func swap(in appDirectory: URL, elleKit: URL?) -> [MutationRecord] {
        guard let elleKit else {
            return [MutationRecord(
                summary: "ElleKit swap skipped",
                detail: "No ElleKit dylib is in the tweak library. Import one in "
                      + "Settings › Tweaks and it will be used automatically.")]
        }

        guard let payload = try? Data(contentsOf: elleKit) else {
            return [MutationRecord(
                summary: "ElleKit swap failed",
                detail: "\(elleKit.lastPathComponent) could not be read.")]
        }

        let targets = locateSubstrateBinaries(in: appDirectory)

        guard !targets.isEmpty else {
            return [MutationRecord(
                summary: "ElleKit swap: nothing to replace",
                detail: "The app embeds no CydiaSubstrate copy. If an injected tweak needs "
                      + "one, inject ElleKit as a tweak instead - the swap only replaces a "
                      + "substrate that is already in the bundle.")]
        }

        var replaced: [String] = []
        var failed: [String] = []

        for target in targets {
            do {
                // Written in place rather than removed and recreated, so the
                // file keeps its permissions and the bundle layout is untouched.
                try payload.write(to: target, options: .atomic)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: target.path)
                replaced.append(relativeName(target, under: appDirectory))
            } catch {
                failed.append(relativeName(target, under: appDirectory))
            }
        }

        var records: [MutationRecord] = []
        if !replaced.isEmpty {
            records.append(MutationRecord(
                summary: "Replaced \(replaced.count) substrate "
                       + "\(replaced.count == 1 ? "binary" : "binaries") with ElleKit",
                detail: replaced.joined(separator: ", ")))
        }
        if !failed.isEmpty {
            records.append(MutationRecord(
                summary: "Could not replace \(failed.count) substrate binaries",
                detail: failed.joined(separator: ", ")))
        }
        return records
    }

    // MARK: - Locating

    /// Finds every substrate binary in the bundle, including inside app
    /// extensions - an appex with its own Frameworks/ carries its own copy.
    private static func locateSubstrateBinaries(in appDirectory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: appDirectory,
            includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }

        var found: [URL] = []
        for case let url as URL in enumerator {
            guard substrateNames.contains(url.lastPathComponent) else { continue }
            let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
            guard isRegular == true, MachOScanner.isMachO(at: url) else { continue }
            found.append(url)
        }
        return found
    }

    private static func relativeName(_ url: URL, under root: URL) -> String {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        guard path.hasPrefix(base) else { return url.lastPathComponent }
        return String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
