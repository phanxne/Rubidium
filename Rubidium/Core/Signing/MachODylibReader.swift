//
//  MachODylibReader.swift
//  Rubidium
//
//  The dylibs an executable asks for, read out of its load commands.
//
//  Not the same list as the .dylib files sitting in Frameworks/, and the
//  difference matters: removing a dylib means deleting an LC_LOAD_DYLIB entry,
//  and zsign matches those by the exact install name recorded in the command -
//  "@rpath/Foo.dylib", not "Foo.dylib". A list read off the filesystem would
//  produce names it could never match.
//

import Foundation
import MachO

enum MachODylibReader {

    // Fat wrappers, in both byte orders.
    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let fatCigam: UInt32 = 0xBEBA_FECA
    private static let arm64CPU: UInt32 = 0x0100_000C

    /// Every dylib the executable loads, in load-command order.
    static func loadedDylibs(ofExecutableAt url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 8
        else { return [] }

        let magic = data.read(UInt32.self, at: 0, swapped: false)
        if magic == fatMagic || magic == fatCigam {
            guard let offset = sliceOffset(in: data) else { return [] }
            return dylibs(in: data, sliceOffset: offset)
        }
        return dylibs(in: data, sliceOffset: 0)
    }

    /// The offset of the arm64 slice, or the first one when there is no arm64.
    ///
    /// Fat headers are always big-endian regardless of the slices they wrap.
    private static func sliceOffset(in data: Data) -> Int? {
        let count = Int(data.read(UInt32.self, at: 4, swapped: true))
        guard count > 0, data.count >= 8 + count * 20 else { return nil }

        var fallback: Int?
        for index in 0..<count {
            let base = 8 + index * 20
            let cpu = data.read(UInt32.self, at: base, swapped: true)
            let offset = Int(data.read(UInt32.self, at: base + 8, swapped: true))
            guard offset < data.count else { continue }
            if cpu == arm64CPU { return offset }
            if fallback == nil { fallback = offset }
        }
        return fallback
    }

    private static func dylibs(in data: Data, sliceOffset: Int) -> [String] {
        guard data.count >= sliceOffset + 28 else { return [] }

        let magic = data.read(UInt32.self, at: sliceOffset, swapped: false)
        let swapped: Bool
        let is64: Bool
        switch magic {
        case MH_MAGIC_64: swapped = false; is64 = true
        case MH_CIGAM_64: swapped = true;  is64 = true
        case MH_MAGIC:    swapped = false; is64 = false
        case MH_CIGAM:    swapped = true;  is64 = false
        default: return []
        }

        let commandCount = Int(data.read(UInt32.self, at: sliceOffset + 16, swapped: swapped))
        var cursor = sliceOffset + (is64 ? 32 : 28)
        var names: [String] = []

        for _ in 0..<commandCount {
            guard data.count >= cursor + 8 else { break }
            let command = data.read(UInt32.self, at: cursor, swapped: swapped)
            let size = Int(data.read(UInt32.self, at: cursor + 4, swapped: swapped))
            guard size >= 8, data.count >= cursor + size else { break }

            if command == UInt32(LC_LOAD_DYLIB)
                || command == LC_LOAD_WEAK_DYLIB
                || command == LC_REEXPORT_DYLIB {
                let nameOffset = Int(data.read(UInt32.self, at: cursor + 8, swapped: swapped))
                if nameOffset >= 12, nameOffset < size,
                   let name = data.cString(at: cursor + nameOffset, limit: cursor + size) {
                    names.append(name)
                }
            }
            cursor += size
        }
        return names
    }
}

private extension Data {

    /// A 32-bit field at a byte offset, honouring the slice's byte order.
    ///
    /// Concrete rather than generic over `FixedWidthInteger`: every field this
    /// file reads is a `UInt32`, and the generic form crashed the type
    /// checker outright.
    func read(_ type: UInt32.Type, at offset: Int, swapped: Bool) -> UInt32 {
        guard offset >= 0, count >= offset + 4 else { return 0 }
        let base = startIndex + offset
        let value = UInt32(self[base])
            | UInt32(self[base + 1]) << 8
            | UInt32(self[base + 2]) << 16
            | UInt32(self[base + 3]) << 24
        return swapped ? value.byteSwapped : value
    }

    /// A NUL-terminated string, bounded by the load command that contains it.
    func cString(at offset: Int, limit: Int) -> String? {
        guard offset >= 0, limit <= count, offset < limit else { return nil }
        let slice = self[(startIndex + offset)..<(startIndex + limit)]
        let bytes = Array(slice.prefix { $0 != 0 })
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
}
