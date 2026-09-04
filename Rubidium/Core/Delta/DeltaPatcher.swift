//
//  DeltaPatcher.swift
//  Rubidium
//
//  Applies a Delta (see DeltaFormat.swift) to an old file to reconstruct the
//  new one - the only half of the delta pipeline that runs on-device. Building
//  a delta needs the old *and* new file together, which only whoever is
//  publishing a repo update has; Rubidium just consumes what they published.
//

import Foundation

enum DeltaPatcher {

    /// Reconstructs the new file from `old` + `delta`, verifying both the old
    /// file's size (the delta was built against a specific original - a
    /// mismatch means it will patch garbage) and the result's size before
    /// returning.
    static func apply(old: Data, delta: Data) throws -> Data {
        let parsed = try Delta.decode(delta)

        guard UInt64(old.count) == parsed.oldSize else {
            throw DeltaFormatError.oldSizeMismatch(expected: parsed.oldSize, actual: UInt64(old.count))
        }

        var result = Data(capacity: Int(parsed.newSize))
        let blockSize = Int(parsed.blockSize)

        for op in parsed.ops {
            switch op {
            case .literal(let bytes):
                result.append(bytes)
            case .copy(let index):
                let start = Int(index) * blockSize
                let end = min(start + blockSize, old.count)
                guard start < old.count, start < end else {
                    throw DeltaFormatError.truncated
                }
                result.append(old.subdata(in: start..<end))
            }
        }

        guard UInt64(result.count) == parsed.newSize else {
            throw DeltaFormatError.sizeMismatch(expected: parsed.newSize, actual: result.count)
        }

        return result
    }

    /// Convenience for the download path: reads the old file and the delta
    /// from disk, patches, and writes the reconstructed file out.
    static func apply(oldFileURL: URL, deltaFileURL: URL, outputURL: URL) throws {
        let old = try Data(contentsOf: oldFileURL, options: .mappedIfSafe)
        let delta = try Data(contentsOf: deltaFileURL, options: .mappedIfSafe)
        let patched = try apply(old: old, delta: delta)
        try patched.write(to: outputURL, options: .atomic)
    }
}
