//
//  DebExtractor.swift
//  Rubidium
//
//  Unpacks a Debian package so the dylibs inside it can be injected.
//
//  A .deb is an ar archive of three members - debian-binary, control.tar.*,
//  data.tar.* - and the payload is the last of those. Only data.tar is unpacked;
//  the control metadata is read for the package name so the tweak can be
//  labelled in the UI, and maintainer scripts are ignored entirely (they are
//  shell scripts meant for a jailbroken root filesystem and have nothing to
//  execute against here).
//
//  Nothing in this file touches Mach-O structure. The dylibs come out as files
//  and are handed to zsign's -l flag, which does the injection.
//

import Foundation

struct DebPackage {
    /// Directory the payload was unpacked into. Caller owns it.
    let root: URL
    /// From the control file, when present.
    let name: String?
    let identifier: String?
    let version: String?
    /// Every `.dylib` found, in the order tweaks are conventionally loaded.
    let dylibs: [URL]
    /// MobileSubstrate filter plists sitting next to the dylibs. Recorded for
    /// display only - they steer injection on a jailbroken device and have no
    /// effect once a dylib is linked directly into the binary.
    let filterPlists: [URL]
}

enum DebExtractorError: LocalizedError {
    case notAnArchive
    case noDataMember
    case noDylibs

    var errorDescription: String? {
        switch self {
        case .notAnArchive:
            return "This is not a Debian package - the ar archive header is missing."
        case .noDataMember:
            return "The package has no data archive, so there is nothing to inject."
        case .noDylibs:
            return "The package contains no .dylib files. Only tweaks that ship a dylib "
                 + "can be injected into an app."
        }
    }
}

enum DebExtractor {

    /// Unpacks `deb` into a new directory under `scratch`.
    static func extract(deb: URL, into scratch: URL) throws -> DebPackage {
        let data = try Data(contentsOf: deb)
        let members = try readArMembers(data)

        guard let payload = members.first(where: { $0.name.hasPrefix("data.tar") })
                ?? members.first(where: { $0.name.hasPrefix("data.") }) else {
            throw DebExtractorError.noDataMember
        }

        let root = scratch.appendingPathComponent(
            deb.deletingPathExtension().lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try Tar.extract(try Decompressor.decompress(payload.data), into: root)

        // Control metadata is a nicety; a package with an unreadable control
        // file is still perfectly injectable.
        var control: [String: String] = [:]
        if let member = members.first(where: { $0.name.hasPrefix("control.tar") }),
           let decompressed = try? Decompressor.decompress(member.data) {
            control = Tar.readControlFile(decompressed)
        }

        var dylibs: [URL] = []
        var plists: [URL] = []
        if let enumerator = FileManager.default.enumerator(at: root,
                                                           includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                switch url.pathExtension.lowercased() {
                case "dylib": dylibs.append(url)
                case "plist" where url.deletingLastPathComponent().lastPathComponent
                                    == "DynamicLibraries":
                    plists.append(url)
                default: break
                }
            }
        }

        guard !dylibs.isEmpty else { throw DebExtractorError.noDylibs }

        return DebPackage(root: root,
                          name: control["Name"] ?? control["Package"],
                          identifier: control["Package"],
                          version: control["Version"],
                          dylibs: dylibs.sorted { $0.lastPathComponent < $1.lastPathComponent },
                          filterPlists: plists)
    }

    // MARK: - ar

    private struct ArMember {
        let name: String
        let data: Data
    }

    /// Parses the ar container.
    ///
    /// Header is 60 bytes of fixed-width ASCII fields; member data is padded to
    /// an even offset. Debian uses short names, but BSD `#1/<len>` extended
    /// names are handled too since some packagers emit them.
    private static func readArMembers(_ data: Data) throws -> [ArMember] {
        let magic = Data("!<arch>\n".utf8)
        guard data.count > magic.count, data.prefix(magic.count) == magic else {
            throw DebExtractorError.notAnArchive
        }

        var members: [ArMember] = []
        var offset = data.startIndex + magic.count

        while offset + 60 <= data.endIndex {
            let header = data.subdata(in: offset..<(offset + 60))
            offset += 60

            func field(_ range: Range<Int>) -> String {
                let lower = header.startIndex + range.lowerBound
                let upper = header.startIndex + range.upperBound
                return String(decoding: header.subdata(in: lower..<upper), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
            }

            var name = field(0..<16)
            guard let size = Int(field(48..<58)), size >= 0 else { break }
            guard offset + size <= data.endIndex else { break }

            var body = data.subdata(in: offset..<(offset + size))
            offset += size + (size % 2)     // members are 2-byte aligned

            // BSD long name: the name is the first `length` bytes of the body.
            if name.hasPrefix("#1/"), let length = Int(name.dropFirst(3)), length <= body.count {
                name = String(decoding: body.prefix(length), as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                body = body.dropFirst(length)
            }
            // GNU short names are terminated with a slash.
            if name.hasSuffix("/") { name.removeLast() }

            members.append(ArMember(name: name, data: body))
        }

        guard !members.isEmpty else { throw DebExtractorError.notAnArchive }
        return members
    }
}

// MARK: - tar

/// Minimal ustar/GNU tar reader.
///
/// Only the entry kinds a tweak actually ships are handled: regular files,
/// directories and symlinks. Device nodes, hard links and sparse files are
/// skipped rather than approximated.
enum Tar {

    private static let blockSize = 512

    static func extract(_ data: Data, into root: URL) throws {
        let fm = FileManager.default
        var offset = data.startIndex
        var pendingLongName: String?

        while offset + blockSize <= data.endIndex {
            let header = data.subdata(in: offset..<(offset + blockSize))
            offset += blockSize

            // Two consecutive zero blocks terminate the archive; one is enough
            // to know there is nothing more to read.
            if header.allSatisfy({ $0 == 0 }) { break }

            func string(_ start: Int, _ length: Int) -> String {
                let lower = header.startIndex + start
                let upper = lower + length
                let slice = header.subdata(in: lower..<upper)
                let terminated = slice.prefix { $0 != 0 }
                return String(decoding: terminated, as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
            }

            let rawName = string(0, 100)
            let prefix = string(345, 155)
            let mode = Int(string(100, 8), radix: 8) ?? 0o644
            let size = Int(string(124, 12), radix: 8) ?? 0
            let typeFlag = header[header.startIndex + 156]
            let linkName = string(157, 100)

            let padded = size + (blockSize - size % blockSize) % blockSize
            guard offset + size <= data.endIndex else { break }
            let body = data.subdata(in: offset..<(offset + size))
            offset += padded

            // GNU long-name entry: its body is the name of the *next* entry.
            if typeFlag == UInt8(ascii: "L") {
                pendingLongName = String(decoding: body.prefix { $0 != 0 }, as: UTF8.self)
                continue
            }

            var name = pendingLongName ?? (prefix.isEmpty ? rawName : "\(prefix)/\(rawName)")
            pendingLongName = nil

            // Tweak archives are rooted at "./".
            while name.hasPrefix("./") { name.removeFirst(2) }
            guard !name.isEmpty, let destination = safeURL(name, under: root) else { continue }

            switch typeFlag {
            case UInt8(ascii: "5"):
                try? fm.createDirectory(at: destination, withIntermediateDirectories: true)

            case UInt8(ascii: "2"):
                // Symlinks are recreated only when they stay inside the payload.
                let resolved = destination.deletingLastPathComponent()
                    .appendingPathComponent(linkName).standardizedFileURL
                guard resolved.path.hasPrefix(root.standardizedFileURL.path) else { continue }
                try? fm.createDirectory(at: destination.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try? fm.createSymbolicLink(at: destination, withDestinationURL: resolved)

            case UInt8(ascii: "0"), 0:
                try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try body.write(to: destination, options: .atomic)
                try? fm.setAttributes([.posixPermissions: NSNumber(value: mode)],
                                      ofItemAtPath: destination.path)

            default:
                continue    // device node, hard link, PAX metadata - not our concern
            }
        }
    }

    /// Reads `control` out of a decompressed control.tar into key/value pairs.
    static func readControlFile(_ data: Data) -> [String: String] {
        guard let text = findFile(named: "control", in: data)
            .flatMap({ String(data: $0, encoding: .utf8) }) else { return [:] }

        var fields: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            // Continuation lines of a folded field start with whitespace.
            guard !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon])
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }
        return fields
    }

    /// Pulls one file's bytes out of a tar without writing anything to disk.
    private static func findFile(named target: String, in data: Data) -> Data? {
        var offset = data.startIndex

        while offset + blockSize <= data.endIndex {
            let header = data.subdata(in: offset..<(offset + blockSize))
            offset += blockSize
            if header.allSatisfy({ $0 == 0 }) { break }

            let nameSlice = header.subdata(in: header.startIndex..<(header.startIndex + 100))
            var name = String(decoding: nameSlice.prefix { $0 != 0 }, as: UTF8.self)
            while name.hasPrefix("./") { name.removeFirst(2) }

            let sizeLower = header.startIndex + 124
            let sizeSlice = header.subdata(in: sizeLower..<(sizeLower + 12))
            let sizeText = String(decoding: sizeSlice.prefix { $0 != 0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            let size = Int(sizeText, radix: 8) ?? 0

            guard offset + size <= data.endIndex else { break }
            if name == target { return data.subdata(in: offset..<(offset + size)) }

            offset += size + (blockSize - size % blockSize) % blockSize
        }
        return nil
    }

    /// Rejects entries that would escape the extraction directory - the tar
    /// equivalent of zip-slip, and just as exploitable.
    private static func safeURL(_ name: String, under root: URL) -> URL? {
        let candidate = root.appendingPathComponent(name).standardizedFileURL
        let base = root.standardizedFileURL.path
        guard candidate.path == base || candidate.path.hasPrefix(base + "/") else { return nil }
        return candidate
    }
}
