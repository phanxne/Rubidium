//
//  MachOScanner.swift
//  Crucible
//
//  Walks an extracted .app and reports every nested Mach-O bundle.
//
//  zsign signs nested code itself, innermost-out. This scanner exists for
//  visibility, not correctness: when a sign fails, knowing exactly which
//  frameworks, dylibs and appexes were in the bundle is usually what explains
//  it (an unexpected appex needing its own profile, a stray dylib, a watch app).
//

import Foundation

struct MachOBundle: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case application  = "App"
        case framework    = "Framework"
        case dylib        = "Dylib"
        case appExtension = "App Extension"
        case watchApp     = "Watch App"
        case executable   = "Executable"
    }

    let id = UUID()
    let kind: Kind
    let name: String
    /// Path relative to the `.app` root.
    let relativePath: String
    let bundleIdentifier: String?
    let sizeInBytes: Int64
    /// Nesting depth, for indented display.
    let depth: Int

    static func == (lhs: MachOBundle, rhs: MachOBundle) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum MachOScanner {

    // Mach-O magic numbers, both endiannesses plus the fat/universal wrappers.
    private static let magics: Set<UInt32> = [
        0xFEED_FACE,   // 32-bit
        0xCEFA_EDFE,   // 32-bit, swapped
        0xFEED_FACF,   // 64-bit
        0xCFFA_EDFE,   // 64-bit, swapped
        0xCAFE_BABE,   // fat
        0xBEBA_FECA    // fat, swapped
    ]

    /// True if the file begins with a Mach-O magic number.
    static func isMachO(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }

        let value = data.withUnsafeBytes { $0.load(as: UInt32.self) }
        return magics.contains(value) || magics.contains(value.byteSwapped)
    }

    /// Enumerates the app bundle and everything signable inside it.
    static func scan(appDirectory: URL) -> [MachOBundle] {
        var results: [MachOBundle] = []

        let info = readInfoPlist(in: appDirectory)
        results.append(
            MachOBundle(kind: .application,
                        name: appDirectory.lastPathComponent,
                        relativePath: ".",
                        bundleIdentifier: info?["CFBundleIdentifier"] as? String,
                        sizeInBytes: size(of: appDirectory),
                        depth: 0)
        )

        scanContainer(appDirectory, relativeTo: appDirectory, depth: 1, into: &results)
        return results
    }

    // MARK: - Traversal

    private static func scanContainer(_ container: URL,
                                      relativeTo root: URL,
                                      depth: Int,
                                      into results: inout [MachOBundle]) {
        let fm = FileManager.default

        // Frameworks/ holds .framework bundles and loose .dylib files.
        let frameworks = container.appendingPathComponent("Frameworks")
        if let entries = try? fm.contentsOfDirectory(at: frameworks,
                                                     includingPropertiesForKeys: nil) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                switch entry.pathExtension {
                case "framework":
                    results.append(describe(entry, kind: .framework, root: root, depth: depth))
                    // Frameworks can embed their own frameworks.
                    scanContainer(entry, relativeTo: root, depth: depth + 1, into: &results)
                case "dylib":
                    results.append(describe(entry, kind: .dylib, root: root, depth: depth))
                default:
                    break
                }
            }
        }

        // PlugIns/ and Extensions/ hold .appex bundles, each its own signable unit.
        for directoryName in ["PlugIns", "Extensions"] {
            let directory = container.appendingPathComponent(directoryName)
            guard let entries = try? fm.contentsOfDirectory(at: directory,
                                                            includingPropertiesForKeys: nil)
            else { continue }

            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where entry.pathExtension == "appex" {
                results.append(describe(entry, kind: .appExtension, root: root, depth: depth))
                scanContainer(entry, relativeTo: root, depth: depth + 1, into: &results)
            }
        }

        // Watch/ holds a companion watchOS app, which drags in its own extension.
        let watch = container.appendingPathComponent("Watch")
        if let entries = try? fm.contentsOfDirectory(at: watch, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "app" {
                results.append(describe(entry, kind: .watchApp, root: root, depth: depth))
                scanContainer(entry, relativeTo: root, depth: depth + 1, into: &results)
            }
        }
    }

    private static func describe(_ url: URL,
                                 kind: MachOBundle.Kind,
                                 root: URL,
                                 depth: Int) -> MachOBundle {
        MachOBundle(kind: kind,
                    name: url.lastPathComponent,
                    relativePath: relativePath(of: url, from: root),
                    bundleIdentifier: readInfoPlist(in: url)?["CFBundleIdentifier"] as? String,
                    sizeInBytes: size(of: url),
                    depth: depth)
    }

    // MARK: - Helpers

    /// The bundle's main binary, per CFBundleExecutable.
    static func mainExecutable(of bundle: URL) -> URL? {
        guard let name = readInfoPlist(in: bundle)?["CFBundleExecutable"] as? String,
              !name.isEmpty else { return nil }
        let executable = bundle.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: executable.path) ? executable : nil
    }

    static func readInfoPlist(in bundle: URL) -> [String: Any]? {
        let plist = bundle.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data,
                                                           format: nil) as? [String: Any]
    }

    private static func relativePath(of url: URL, from root: URL) -> String {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        guard path.hasPrefix(base) else { return url.lastPathComponent }
        return String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func size(of url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true, let size = values?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
