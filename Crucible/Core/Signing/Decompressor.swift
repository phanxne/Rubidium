//
//  Decompressor.swift
//  Crucible
//
//  Decompression for the payloads inside a .deb.
//
//  Apple's Compression framework covers what Debian archives actually use, with
//  one wrinkle worth knowing: COMPRESSION_ZLIB is *raw* DEFLATE, not gzip. A
//  .tar.gz therefore needs its gzip header parsed off by hand before the
//  remainder can be inflated. bzip2 has no system decoder at all and is
//  reported as unsupported rather than silently producing garbage.
//

import Compression
import Foundation

enum CompressionFormat {
    case gzip
    case xz
    case bzip2
    case none

    /// Sniffs the format from the leading bytes rather than the file extension,
    /// because .deb payloads are occasionally misnamed.
    static func detect(_ data: Data) -> CompressionFormat {
        if data.count >= 2, data[data.startIndex] == 0x1F, data[data.startIndex + 1] == 0x8B {
            return .gzip
        }
        // "\xFD7zXZ\0"
        if data.count >= 6,
           Array(data.prefix(6)) == [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00] {
            return .xz
        }
        if data.count >= 3, Array(data.prefix(3)) == [0x42, 0x5A, 0x68] {  // "BZh"
            return .bzip2
        }
        return .none
    }
}

enum DecompressionError: LocalizedError {
    case unsupportedFormat(String)
    case truncatedHeader
    case streamFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name):
            return "\(name) compression is not supported on iOS. Repackage the .deb with "
                 + "gzip or xz compression."
        case .truncatedHeader:
            return "The compressed data ends inside its header and cannot be read."
        case .streamFailed:
            return "The compressed data could not be decoded. It may be corrupt."
        }
    }
}

enum Decompressor {

    /// Decompresses `data`, detecting the format from its magic bytes.
    static func decompress(_ data: Data) throws -> Data {
        switch CompressionFormat.detect(data) {
        case .none:  return data
        case .gzip:  return try inflate(stripGzipHeader(data), algorithm: COMPRESSION_ZLIB)
        case .xz:    return try inflate(data, algorithm: COMPRESSION_LZMA)
        case .bzip2: throw DecompressionError.unsupportedFormat("bzip2")
        }
    }

    // MARK: - gzip framing

    /// Returns the raw DEFLATE stream inside a gzip member.
    ///
    /// RFC 1952: a fixed 10-byte header, then optional extra field, filename,
    /// comment and header CRC, each present only if its FLG bit is set. The
    /// 8-byte trailer needs no handling - the inflater stops at the end of the
    /// DEFLATE stream and ignores what follows.
    private static func stripGzipHeader(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 10 else { throw DecompressionError.truncatedHeader }

        let flags = bytes[3]
        var index = 10

        func require(_ count: Int) throws {
            guard index + count <= bytes.count else { throw DecompressionError.truncatedHeader }
        }

        if flags & 0x04 != 0 {                       // FEXTRA
            try require(2)
            let length = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            index += 2
            try require(length)
            index += length
        }
        if flags & 0x08 != 0 {                       // FNAME, NUL-terminated
            index = try skipCString(bytes, from: index)
        }
        if flags & 0x10 != 0 {                       // FCOMMENT, NUL-terminated
            index = try skipCString(bytes, from: index)
        }
        if flags & 0x02 != 0 {                       // FHCRC
            try require(2)
            index += 2
        }

        guard index < bytes.count else { throw DecompressionError.truncatedHeader }
        return data.subdata(in: (data.startIndex + index)..<data.endIndex)
    }

    private static func skipCString(_ bytes: [UInt8], from start: Int) throws -> Int {
        var index = start
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        guard index < bytes.count else { throw DecompressionError.truncatedHeader }
        return index + 1        // step past the terminator
    }

    // MARK: - Stream

    private static func inflate(_ data: Data, algorithm: compression_algorithm) throws -> Data {
        guard !data.isEmpty else { return Data() }

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }

        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, algorithm)
                == COMPRESSION_STATUS_OK else {
            throw DecompressionError.streamFailed
        }
        defer { compression_stream_destroy(stream) }

        let bufferSize = 256 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destination.deallocate() }

        var output = Data()
        var status = COMPRESSION_STATUS_OK

        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count

            repeat {
                stream.pointee.dst_ptr = destination
                stream.pointee.dst_size = bufferSize

                // All the input is available up front, so finalize immediately:
                // without it the decoder waits for more input and never reports END.
                status = compression_stream_process(
                    stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))

                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 { output.append(destination, count: produced) }
            } while status == COMPRESSION_STATUS_OK
        }

        guard status == COMPRESSION_STATUS_END else { throw DecompressionError.streamFailed }
        return output
    }
}
