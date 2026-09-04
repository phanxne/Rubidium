//
//  IDTTSScanner.swift
//  Rubidium
//
//  "I Don't Trust This Shit" - a pre-install X-ray for sideloaded IPAs.
//
//  Nobody in this space shows you what's actually inside the binary before
//  you run it: which dylibs got linked in beyond what Apple shipped, which
//  rpaths were added, which entitlements the code signature actually claims.
//  This walks the real Mach-O load commands and code signature blob to
//  answer that, instead of asking the user to trust a repo's changelog.
//

import Foundation

struct IDTTSReport: Sendable {

    struct DylibEntry: Identifiable, Sendable, Hashable {
        let id = UUID()
        let path: String
        let isSuspicious: Bool
    }

    let executableName: String
    let dylibs: [DylibEntry]
    let rpaths: [String]
    let entitlementKeys: [String]
    let suspiciousEntitlementKeys: [String]
    let hasCodeSignature: Bool

    var suspiciousDylibCount: Int { dylibs.filter(\.isSuspicious).count }
    var isClean: Bool { suspiciousDylibCount == 0 && suspiciousEntitlementKeys.isEmpty }
}

enum IDTTSScannerError: LocalizedError {
    case noPayload
    case noAppBundle
    case noExecutable
    case unreadableBinary

    var errorDescription: String? {
        switch self {
        case .noPayload:      return "The archive has no Payload folder."
        case .noAppBundle:    return "No .app bundle was found inside Payload."
        case .noExecutable:   return "The app bundle has no main executable."
        case .unreadableBinary: return "The main executable could not be parsed as Mach-O."
        }
    }
}

enum IDTTSScanner {

    /// Names known from real-world tweak injection (ElleKit's predecessors and
    /// contemporaries) - a dylib named exactly one of these is almost never an
    /// innocent bundled framework.
    private static let knownInjectionNames: Set<String> = [
        "ellekit", "cydiasubstrate", "substrate", "substitute",
        "libhooker", "cynject", "tweakinject", "fishhook"
    ]

    /// Scans an on-disk IPA end to end: unzip to scratch, locate the .app,
    /// parse its main executable's load commands and code signature.
    static func scanIPA(at ipaURL: URL) async throws -> IDTTSReport {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("idtts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        try await ZsignBridge.unzip(archive: ipaURL, into: scratch) { _, _ in true }

        let payload = scratch.appendingPathComponent("Payload", isDirectory: true)
        guard FileManager.default.fileExists(atPath: payload.path) else {
            throw IDTTSScannerError.noPayload
        }
        guard let appDirectory = try FileManager.default
            .contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" })
        else { throw IDTTSScannerError.noAppBundle }

        guard let executable = MachOScanner.mainExecutable(of: appDirectory) else {
            throw IDTTSScannerError.noExecutable
        }

        let bundledNames = Set(
            MachOScanner.scan(appDirectory: appDirectory)
                .filter { $0.kind == .framework || $0.kind == .dylib }
                .map { ($0.name as NSString).deletingPathExtension.lowercased() }
        )

        return try scanExecutable(at: executable, bundledNames: bundledNames)
    }

    // MARK: - Mach-O parsing

    private static func scanExecutable(at url: URL, bundledNames: Set<String>) throws -> IDTTSReport {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 4 else { throw IDTTSScannerError.unreadableBinary }

        let sliceOffset = try Self.thinSliceOffset(in: data)
        let (dylibPaths, rpaths, codeSignatureRange) = try parseLoadCommands(data, at: sliceOffset)

        let dylibs = dylibPaths.map { path -> IDTTSReport.DylibEntry in
            IDTTSReport.DylibEntry(path: path, isSuspicious: isSuspicious(path, bundledNames: bundledNames))
        }

        var entitlementKeys: [String] = []
        var hasSignature = false
        if let range = codeSignatureRange,
           let entitlements = readEntitlements(data, codeSignatureOffset: sliceOffset + range.offset) {
            hasSignature = true
            entitlementKeys = entitlements.keys.sorted()
        }

        let suspiciousKeys = entitlementKeys.filter(isSuspiciousEntitlement)

        return IDTTSReport(executableName: url.lastPathComponent,
                           dylibs: dylibs,
                           rpaths: rpaths,
                           entitlementKeys: entitlementKeys,
                           suspiciousEntitlementKeys: suspiciousKeys,
                           hasCodeSignature: hasSignature)
    }

    /// If the binary is a fat/universal wrapper, returns the byte offset of the
    /// first arm64 slice (falling back to the first slice present). Thin
    /// binaries - the normal case for an App Store-derived IPA - return 0.
    private static func thinSliceOffset(in data: Data) throws -> Int {
        let magic: UInt32 = readBE(data, at: 0)
        guard magic == 0xCAFE_BABE else { return 0 } // not a fat wrapper

        let count: UInt32 = readBE(data, at: 4)
        var fallback: Int?
        for index in 0..<Int(count) {
            let entryOffset = 8 + index * 20
            guard entryOffset + 20 <= data.count else { break }
            let cpuType: Int32 = Int32(bitPattern: readBE(data, at: entryOffset))
            let offset: UInt32 = readBE(data, at: entryOffset + 8)
            if fallback == nil { fallback = Int(offset) }
            if cpuType == 0x0100_000C { return Int(offset) } // CPU_TYPE_ARM64
        }
        guard let fallback else { throw IDTTSScannerError.unreadableBinary }
        return fallback
    }

    private static func parseLoadCommands(
        _ data: Data, at sliceOffset: Int
    ) throws -> (dylibs: [String], rpaths: [String], codeSignature: (offset: Int, size: Int)?) {
        guard sliceOffset + 32 <= data.count else { throw IDTTSScannerError.unreadableBinary }

        let magic: UInt32 = readLE(data, at: sliceOffset)
        let is64: Bool
        switch magic {
        case 0xFEED_FACF: is64 = true
        case 0xFEED_FACE: is64 = false
        default: throw IDTTSScannerError.unreadableBinary
        }

        let ncmds: UInt32 = readLE(data, at: sliceOffset + 16)
        let headerSize = is64 ? 32 : 28
        var cursor = sliceOffset + headerSize

        var dylibs: [String] = []
        var rpaths: [String] = []
        var codeSignature: (offset: Int, size: Int)?

        for _ in 0..<ncmds {
            guard cursor + 8 <= data.count else { break }
            let cmd: UInt32 = readLE(data, at: cursor)
            let cmdSize: UInt32 = readLE(data, at: cursor + 4)
            guard cmdSize >= 8, cursor + Int(cmdSize) <= data.count else { break }

            switch cmd {
            case 0x0C, 0x8000_0018, 0x8000_001F: // LC_LOAD_DYLIB / WEAK / REEXPORT
                let nameOffset: UInt32 = readLE(data, at: cursor + 8)
                if let name = cString(data, at: cursor + Int(nameOffset)) { dylibs.append(name) }
            case 0x8000_001C: // LC_RPATH
                let pathOffset: UInt32 = readLE(data, at: cursor + 8)
                if let path = cString(data, at: cursor + Int(pathOffset)) { rpaths.append(path) }
            case 0x1D: // LC_CODE_SIGNATURE
                let dataOff: UInt32 = readLE(data, at: cursor + 8)
                let dataSize: UInt32 = readLE(data, at: cursor + 12)
                codeSignature = (Int(dataOff), Int(dataSize))
            default:
                break
            }
            cursor += Int(cmdSize)
        }

        return (dylibs, rpaths, codeSignature)
    }

    /// Walks the CS_SuperBlob to find and decode the entitlements plist.
    private static func readEntitlements(_ data: Data, codeSignatureOffset: Int) -> [String: Any]? {
        guard codeSignatureOffset + 12 <= data.count else { return nil }
        let magic: UInt32 = readBE(data, at: codeSignatureOffset)
        guard magic == 0xFADE_0CC0 else { return nil } // CSMAGIC_EMBEDDED_SIGNATURE

        let count: UInt32 = readBE(data, at: codeSignatureOffset + 8)
        for index in 0..<Int(count) {
            let entryOffset = codeSignatureOffset + 12 + index * 8
            guard entryOffset + 8 <= data.count else { break }
            let type: UInt32 = readBE(data, at: entryOffset)
            guard type == 5 else { continue } // CSSLOT_ENTITLEMENTS
            let blobOffset = codeSignatureOffset + Int(readBE(data, at: entryOffset + 4) as UInt32)
            guard blobOffset + 8 <= data.count else { return nil }
            let blobMagic: UInt32 = readBE(data, at: blobOffset)
            guard blobMagic == 0xFADE_7171 else { return nil }
            let blobLength = Int(readBE(data, at: blobOffset + 4) as UInt32)
            guard blobOffset + blobLength <= data.count, blobLength > 8 else { return nil }
            let xml = data.subdata(in: (blobOffset + 8)..<(blobOffset + blobLength))
            return (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any]
        }
        return nil
    }

    // MARK: - Heuristics

    private static func isSuspicious(_ path: String, bundledNames: Set<String>) -> Bool {
        if path.hasPrefix("/usr/lib/") || path.hasPrefix("/System/Library/") { return false }

        let base = (path as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension.lowercased()

        if knownInjectionNames.contains(stem) { return true }

        // An @rpath/@executable_path reference to a dylib actually bundled in
        // this app's own Frameworks/ is normal (Swift runtime, first-party
        // frameworks). One that points nowhere in the bundle is unexplained.
        if path.hasPrefix("@rpath/") || path.hasPrefix("@executable_path/") || path.hasPrefix("@loader_path/") {
            return !bundledNames.contains(stem)
        }

        // Any other absolute path outside the two Apple system roots above.
        return true
    }

    private static let sensitiveEntitlementSubstrings = [
        "task_for_pid", "get-task-allow", "run-unsigned-code",
        "com.apple.private.", "com.apple.security.cs.disable-",
        "dynamic-code-signing", "debugger"
    ]

    private static func isSuspiciousEntitlement(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return sensitiveEntitlementSubstrings.contains { lowered.contains($0) }
    }

    // MARK: - Byte helpers

    private static func readLE(_ data: Data, at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return data.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).littleEndian
        }
    }

    private static func readBE(_ data: Data, at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return data.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).bigEndian
        }
    }

    private static func cString(_ data: Data, at offset: Int) -> String? {
        guard offset >= 0, offset < data.count else { return nil }
        var end = offset
        while end < data.count, data[end] != 0 { end += 1 }
        return String(data: data.subdata(in: offset..<end), encoding: .utf8)
    }
}
