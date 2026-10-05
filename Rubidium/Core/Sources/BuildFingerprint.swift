//
//  BuildFingerprint.swift
//  Rubidium
//
//  What an IPA contains, reduced to the two facts that tell builds apart.
//
//  - Which libraries it carries. A tweak is a dynamic library injected into the
//    app, so "which tweaks does this build have" is a list of file names inside
//    the bundle - the same on every repository, whatever the publisher wrote or
//    did not write in a description.
//  - A digest of every path and CRC-32 in the archive. Two builds with the same
//    digest are the same file, however many times it was uploaded and under
//    however many names.
//
//  Nothing here reads a name, a note or a handle. That is deliberate: every
//  heuristic that does is tuned to one repository's habits and silently wrong
//  on the next.
//

import Foundation
import CryptoKit

struct BuildFingerprint: Codable, Hashable {

    /// Libraries inside the app bundle, as paths relative to it -
    /// "Frameworks/YTLite.dylib", "tweak.dylib" - sorted.
    var libraries: [String]
    /// Equal digests are byte-identical archives.
    var digest: String
    var entryCount: Int
    var contentLength: Int64

    /// The fingerprint of an archive, or nil when it does not hold an app.
    static func make(entries: [ZipEntry], contentLength: Int64) -> BuildFingerprint? {
        var libraries: Set<String> = []
        var holdsAnApp = false

        for entry in entries {
            guard let item = item(for: entry.name) else { continue }
            holdsAnApp = true
            if isLibrary(item) { libraries.insert(item) }
        }
        guard holdsAnApp else { return nil }

        // Sorted so the digest does not depend on the order a packer happened
        // to write the archive in.
        let lines = entries
            .map { "\($0.name)\t\($0.crc32)\t\($0.uncompressedSize)" }
            .sorted()
        var hasher = SHA256()
        for line in lines { hasher.update(data: Data(line.utf8)); hasher.update(data: Data([10])) }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        return BuildFingerprint(libraries: libraries.sorted(),
                                digest: digest,
                                entryCount: entries.count,
                                contentLength: contentLength)
    }

    /// The top-level thing inside the app bundle that a path belongs to.
    ///
    /// "Payload/Foo.app/Frameworks/Bar.framework/Bar" belongs to
    /// "Frameworks/Bar.framework"; "Payload/Foo.app/tweak.dylib" to
    /// "tweak.dylib". A plain directory - one with no extension, like
    /// Frameworks or PlugIns - is looked through to what it holds, because the
    /// directory itself says nothing; a bundle (Bar.framework, Foo.appex) is
    /// the unit.
    static func item(for path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { return nil }
        let relative = Array(parts[2...])
        guard let first = relative.first, !first.isEmpty else { return nil }

        if !first.contains("."), relative.count > 1, !relative[1].isEmpty {
            return first + "/" + relative[1]
        }
        return first
    }

    /// Dynamic libraries and frameworks: the form an injected tweak takes.
    /// This is a fact about iOS bundles, not about any repository.
    static func isLibrary(_ item: String) -> Bool {
        let name = item.split(separator: "/").last.map(String.init) ?? item
        return name.hasSuffix(".dylib") || name.hasSuffix(".framework")
    }

    /// "Frameworks/YTLite.dylib" -> "YTLite".
    static func displayName(ofLibrary item: String) -> String {
        var name = item.split(separator: "/").last.map(String.init) ?? item
        for suffix in [".dylib", ".framework"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name
    }
}
