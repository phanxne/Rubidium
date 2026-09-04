//
//  DeltaBuilder.swift
//  Crucible
//
//  Builds a Delta from an old file and a new one - rsync's algorithm: hash the
//  old file into fixed-size blocks, then slide a window over the new file
//  looking for those blocks. A match becomes a cheap `.copy`; everything else
//  accumulates as a `.literal` run.
//
//  Nothing on-device calls this today - the app only ever applies a delta
//  someone else published (DeltaPatcher). It lives here anyway because the
//  format needs one implementation both sides agree on, and because it is
//  what a repo maintainer would run (via this same Swift, or a port of it) to
//  produce the deltas Crucible downloads.
//

import CryptoKit
import Foundation

enum DeltaBuilder {

    /// 64KB balances two costs: too small and the signature table (and its
    /// hashing) gets expensive relative to the savings; too large and a small
    /// real change forces a bigger literal run around it.
    static let defaultBlockSize: UInt32 = 64 * 1024

    private struct Signature {
        // weak checksum -> (strong hash -> block index). Collisions on the
        // weak checksum are common by design (it is only 32 bits over many
        // blocks); the strong hash inside resolves them for real.
        var byWeak: [UInt32: [(strong: SHA256Digest, index: UInt32)]] = [:]
    }

    static func build(old: Data, new: Data, blockSize: UInt32 = defaultBlockSize) -> Delta {
        let blockSize = Int(blockSize)
        let signature = buildSignature(old, blockSize: blockSize)

        var ops: [DeltaOp] = []
        var literalStart = new.startIndex
        var cursor = new.startIndex

        func flushLiteral(upTo end: Data.Index) {
            guard literalStart < end else { return }
            ops.append(.literal(new.subdata(in: literalStart..<end)))
        }

        guard !new.isEmpty else {
            return Delta(blockSize: UInt32(blockSize), oldSize: UInt64(old.count),
                        newSize: UInt64(new.count), ops: [])
        }

        var window = RollingWindow(data: new, start: cursor, length: blockSize)

        while cursor < new.endIndex {
            let remaining = new.endIndex - cursor
            let windowLength = min(blockSize, remaining)
            if window.length != windowLength { window = RollingWindow(data: new, start: cursor, length: windowLength) }

            if windowLength == blockSize,
               let candidates = signature.byWeak[window.checksum] {
                let blockData = new.subdata(in: cursor..<(cursor + windowLength))
                let strong = SHA256.hash(data: blockData)
                if let match = candidates.first(where: { $0.strong == strong }) {
                    flushLiteral(upTo: cursor)
                    ops.append(.copy(blockIndex: match.index))
                    cursor += windowLength
                    literalStart = cursor
                    if cursor < new.endIndex {
                        window = RollingWindow(data: new,
                                               start: cursor,
                                               length: min(blockSize, new.endIndex - cursor))
                    }
                    continue
                }
            }

            // No match at this position: advance one byte and keep looking.
            if cursor + 1 < new.endIndex {
                window.roll()
            }
            cursor += 1
        }

        flushLiteral(upTo: new.endIndex)

        return Delta(blockSize: UInt32(blockSize),
                    oldSize: UInt64(old.count),
                    newSize: UInt64(new.count),
                    ops: ops)
    }

    private static func buildSignature(_ old: Data, blockSize: Int) -> Signature {
        var signature = Signature()
        guard blockSize > 0, !old.isEmpty else { return signature }

        var index: UInt32 = 0
        var offset = old.startIndex
        while offset < old.endIndex {
            let end = min(offset + blockSize, old.endIndex)
            let block = old.subdata(in: offset..<end)
            let weak = RollingWindow.checksum(of: block)
            let strong = SHA256.hash(data: block)
            signature.byWeak[weak, default: []].append((strong: strong, index: index))

            offset = end
            index += 1
        }
        return signature
    }
}

/// Adler-32-style rolling checksum (the classic rsync weak checksum): O(1) to
/// slide the window by one byte instead of re-summing it.
private struct RollingWindow {
    private static let modulus: UInt32 = 65_536

    let data: Data
    private(set) var start: Data.Index
    private(set) var length: Int
    private var a: UInt32 = 0
    private var b: UInt32 = 0

    var checksum: UInt32 { (b &* Self.modulus) &+ a }

    init(data: Data, start: Data.Index, length: Int) {
        self.data = data
        self.start = start
        self.length = length
        guard length > 0, start + length <= data.endIndex else { return }
        var aAccum: UInt32 = 0
        var bAccum: UInt32 = 0
        for i in 0..<length {
            let byte = UInt32(data[start + i])
            aAccum = (aAccum &+ byte) % Self.modulus
            bAccum = (bAccum &+ UInt32(length - i) &* byte) % Self.modulus
        }
        a = aAccum
        b = bAccum
    }

    /// Slides the window forward by one byte: drops `data[start]`, picks up
    /// `data[start + length]`.
    mutating func roll() {
        guard start + length < data.endIndex else { return }
        let outgoing = UInt32(data[start])
        let incoming = UInt32(data[start + length])
        a = (a &+ Self.modulus &- outgoing &+ incoming) % Self.modulus
        b = (b &+ Self.modulus &- (UInt32(length) &* outgoing) % Self.modulus &+ a) % Self.modulus
        start += 1
    }

    static func checksum(of block: Data) -> UInt32 {
        var aAccum: UInt32 = 0
        var bAccum: UInt32 = 0
        let length = block.count
        for (i, byte) in block.enumerated() {
            aAccum = (aAccum &+ UInt32(byte)) % modulus
            bAccum = (bAccum &+ UInt32(length - i) &* UInt32(byte)) % modulus
        }
        return (bAccum &* modulus) &+ aAccum
    }
}
