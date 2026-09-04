//
//  DeltaFormat.swift
//  Rubidium
//
//  The on-disk shape of a Rubidium delta: a sequence of instructions that
//  reconstruct a new file from an old one plus a small patch, rsync-style -
//  "copy this block from the old file" is nearly free, only genuinely changed
//  bytes are carried as literals.
//
//  Deliberately not bsdiff/xdelta: those need a vendored C library and a
//  bridging header for a feature this app only ever needs to read, never
//  produce on-device. This format is pure Swift, decodes with no dependency
//  beyond Foundation, and a repo wanting to publish deltas runs the same
//  algorithm (DeltaBuilder, also in this file's neighbourhood) offline.
//

import Foundation

enum DeltaFormatError: LocalizedError {
    case badMagic
    case unsupportedVersion(UInt8)
    case truncated
    case oldSizeMismatch(expected: UInt64, actual: UInt64)
    case sizeMismatch(expected: UInt64, actual: Int)

    var errorDescription: String? {
        switch self {
        case .badMagic:
            return "That file is not a Rubidium delta."
        case .unsupportedVersion(let version):
            return "This delta needs a newer Rubidium (format v\(version))."
        case .truncated:
            return "The delta file is truncated or corrupt."
        case .oldSizeMismatch(let expected, let actual):
            return "This delta was built against a \(expected)-byte original; "
                 + "the one on disk is \(actual) bytes. Re-download the app fresh."
        case .sizeMismatch(let expected, let actual):
            return "The patched file came out \(actual) bytes, expected \(expected). "
                 + "The delta or the original is corrupt."
        }
    }
}

enum DeltaOp: Equatable {
    /// Bytes carried verbatim in the delta - genuinely new or changed content.
    case literal(Data)
    /// Reuse block `index` (0-based, `blockSize` bytes, shorter for the last
    /// block) from the old file unchanged.
    case copy(blockIndex: UInt32)
}

/// A decoded delta: the block size it was built with, the old file's exact
/// size (a correctness check before patching starts), and the op stream.
struct Delta: Equatable {
    static let magic: [UInt8] = Array("CRDL".utf8)
    static let currentVersion: UInt8 = 1

    var blockSize: UInt32
    var oldSize: UInt64
    var newSize: UInt64
    var ops: [DeltaOp]

    // MARK: Encoding

    func encoded() -> Data {
        var data = Data(Self.magic)
        data.append(Self.currentVersion)
        data.appendLE(blockSize)
        data.appendLE(oldSize)
        data.appendLE(newSize)

        for op in ops {
            switch op {
            case .literal(let bytes):
                data.append(1)
                data.appendLE(UInt32(bytes.count))
                data.append(bytes)
            case .copy(let index):
                data.append(2)
                data.appendLE(index)
            }
        }
        data.append(0) // end marker

        return data
    }

    // MARK: Decoding

    static func decode(_ data: Data) throws -> Delta {
        var cursor = data.startIndex

        guard data.count >= magic.count + 1 + 4 + 8 + 8 else { throw DeltaFormatError.truncated }
        guard Array(data[cursor..<(cursor + magic.count)]) == magic else {
            throw DeltaFormatError.badMagic
        }
        cursor += magic.count

        let version = data[cursor]
        cursor += 1
        guard version == currentVersion else { throw DeltaFormatError.unsupportedVersion(version) }

        let blockSize: UInt32 = try data.readLE(at: &cursor)
        let oldSize: UInt64 = try data.readLE(at: &cursor)
        let newSize: UInt64 = try data.readLE(at: &cursor)

        var ops: [DeltaOp] = []
        while true {
            guard cursor < data.endIndex else { throw DeltaFormatError.truncated }
            let tag = data[cursor]
            cursor += 1

            switch tag {
            case 0:
                return Delta(blockSize: blockSize, oldSize: oldSize, newSize: newSize, ops: ops)
            case 1:
                let length: UInt32 = try data.readLE(at: &cursor)
                guard cursor + Int(length) <= data.endIndex else { throw DeltaFormatError.truncated }
                ops.append(.literal(data.subdata(in: cursor..<(cursor + Int(length)))))
                cursor += Int(length)
            case 2:
                let index: UInt32 = try data.readLE(at: &cursor)
                ops.append(.copy(blockIndex: index))
            default:
                throw DeltaFormatError.truncated
            }
        }
    }
}

// MARK: - Little-endian byte helpers

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt64) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func readLE(at cursor: inout Index) throws -> UInt32 {
        guard cursor + 4 <= endIndex else { throw DeltaFormatError.truncated }
        let value = subdata(in: cursor..<(cursor + 4)).withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).littleEndian
        }
        cursor += 4
        return value
    }

    func readLE(at cursor: inout Index) throws -> UInt64 {
        guard cursor + 8 <= endIndex else { throw DeltaFormatError.truncated }
        let value = subdata(in: cursor..<(cursor + 8)).withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self).littleEndian
        }
        cursor += 8
        return value
    }
}
