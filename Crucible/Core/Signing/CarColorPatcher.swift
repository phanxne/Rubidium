//
//  CarColorPatcher.swift
//  Crucible
//
//  Randomizes every named colour compiled into an asset catalog (Assets.car),
//  in place, without touching anything else in the file.
//
//  A compiled colour is a small, fixed-size, self-describing record (the
//  reverse-engineered `csicolor` struct: a 'COLR' tag, a colour-space id, a
//  component count, then that many little-endian doubles - RGBA order for
//  the common case). Its neighbours in the file are BOM-tree structures this
//  does not otherwise understand, so this never parses those: it scans the
//  raw bytes for the tag, validates the handful of fields that make a false
//  positive implausible, and overwrites only the component doubles that
//  follow - same length in, same length out, nothing before or after moves.
//  A named/extended colour carries a second 'COLR' marker after its
//  components (colour-name metadata); the version/component-count checks
//  below reject that marker as a match rather than misreading a string
//  length as a component count.
//
//  Alpha is left alone - randomizing it risks an invisible layer, which is a
//  different joke to the one this feature promises. Red, green and blue are
//  the ones that make the result "legible by coincidence only".
//
//  Caveat this file cannot resolve on its own: the exact byte layout here is
//  taken from independent reverse-engineering write-ups, not from Apple, and
//  has not been verified against a real compiled Assets.car in this
//  environment. Treat a first real run as the actual test.
//

import Foundation

enum CarColorPatcher {

    /// 'COLR', as the four bytes a little-endian `UInt32` write of the
    /// documented tag value (0x434F4C52) produces in the file.
    private static let colorTag: [UInt8] = [0x52, 0x4C, 0x4F, 0x43]

    private static let maxPlausibleComponents: UInt32 = 8
    private static let headerLength = 16 // tag + version + colorSpaceID + numberOfComponents

    /// Rewrites every colour record found in `data`. Returns the number of
    /// records changed; `data` is mutated in place.
    @discardableResult
    static func randomizeColors(in data: inout Data) -> Int {
        var changed = 0
        var searchStart = data.startIndex

        while let tagRange = range(of: colorTag, in: data, from: searchStart) {
            defer { searchStart = data.index(after: tagRange.lowerBound) }

            guard let record = readRecord(in: data, tagStart: tagRange.lowerBound) else { continue }
            write(record, into: &data)
            changed += 1
        }

        return changed
    }

    /// Every `.car` file inside `appDirectory`, patched on disk.
    @discardableResult
    static func randomizeColors(inAppAt appDirectory: URL) -> [MutationRecord] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: appDirectory, includingPropertiesForKeys: nil)
        else { return [] }

        var records: [MutationRecord] = []
        for case let url as URL in enumerator where url.lastPathComponent == "Assets.car" {
            guard var data = try? Data(contentsOf: url) else { continue }
            let changed = randomizeColors(in: &data)
            guard changed > 0 else { continue }
            guard (try? data.write(to: url, options: .atomic)) != nil else { continue }

            let relative = url.path.replacingOccurrences(of: appDirectory.path + "/", with: "")
            records.append(MutationRecord(
                summary: "Randomized \(changed) colour\(changed == 1 ? "" : "s") in \(relative)",
                detail: nil))
        }
        return records
    }

    // MARK: - One record

    private struct ColorRecord {
        let componentsStart: Data.Index
        let componentCount: Int
    }

    private static func readRecord(in data: Data, tagStart: Data.Index) -> ColorRecord? {
        let headerEnd = data.index(tagStart, offsetBy: headerLength, limitedBy: data.endIndex)
        guard let headerEnd else { return nil }

        // version: 4 bytes right after the tag, must be 0.
        let versionStart = data.index(tagStart, offsetBy: 4)
        guard readUInt32LE(data, at: versionStart) == 0 else { return nil }

        // numberOfComponents: 4 bytes after colorSpaceID. A named colour's
        // trailing metadata block puts a UTF-8 encoding tag (1) here instead
        // of a component count, and then a string length in the next field -
        // the range check below is what tells the two apart in practice,
        // since a real component count is never more than a handful.
        let countStart = data.index(tagStart, offsetBy: 12)
        guard let count = readUInt32LE(data, at: countStart),
              count >= 1, count <= maxPlausibleComponents
        else { return nil }

        let componentsLength = Int(count) * MemoryLayout<Double>.size
        guard let componentsEnd = data.index(headerEnd, offsetBy: componentsLength,
                                             limitedBy: data.endIndex),
              componentsEnd <= data.endIndex
        else { return nil }

        return ColorRecord(componentsStart: headerEnd, componentCount: Int(count))
    }

    /// Overwrites RGB (the first three components, when present) with fresh
    /// random values in 0...1. Alpha and any component beyond the fourth are
    /// left exactly as compiled.
    private static func write(_ record: ColorRecord, into data: inout Data) {
        let rgbCount = min(record.componentCount, 3)
        var offset = record.componentsStart
        for _ in 0..<rgbCount {
            let value = Double.random(in: 0...1)
            withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes in
                data.replaceSubrange(offset..<data.index(offset, offsetBy: 8), with: bytes)
            }
            offset = data.index(offset, offsetBy: 8)
        }
    }

    // MARK: - Byte helpers

    private static func readUInt32LE(_ data: Data, at index: Data.Index) -> UInt32? {
        guard let end = data.index(index, offsetBy: 4, limitedBy: data.endIndex), end <= data.endIndex
        else { return nil }
        let bytes = data[index..<end]
        return bytes.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self))
        }
    }

    /// First occurrence of `pattern` in `data` at or after `start`, naive
    /// scan. `.car` files are a few hundred KB to a few MB - not large enough
    /// to need anything cleverer than this.
    private static func range(of pattern: [UInt8], in data: Data, from start: Data.Index) -> Range<Data.Index>? {
        guard !pattern.isEmpty else { return nil }
        var index = start
        let lastPossible = data.index(data.endIndex, offsetBy: -pattern.count, limitedBy: data.startIndex)
        guard let lastPossible else { return nil }

        while index <= lastPossible {
            var matched = true
            for (offset, byte) in pattern.enumerated() where data[data.index(index, offsetBy: offset)] != byte {
                matched = false
                break
            }
            if matched {
                return index..<data.index(index, offsetBy: pattern.count)
            }
            index = data.index(after: index)
        }
        return nil
    }
}
