//
//  ZipDirectory.swift
//  Rubidium
//
//  Reads the list of files inside a zip without reading the zip.
//
//  A zip keeps its table of contents - the central directory - at the very end
//  of the file, so two ranged reads are enough to know everything an IPA
//  contains: the last few kilobytes, which say where the directory is, and
//  then the directory itself. For a 130 MB IPA that is about 2 MB, and it
//  yields every path and CRC-32 in the archive.
//
//  This is what lets Rubidium describe a build by what is *in* it rather than
//  by what its publisher chose to write about it. Repositories have no field
//  for "which tweaks does this carry", so any answer built from names and
//  notes is built from one repository's habits; the contents are the same
//  everywhere.
//
//  The parsing is separate from the reading so it can be tested against zips
//  assembled in memory, and so the same code serves a remote file and a local
//  one.
//

import Foundation

/// One file inside a zip, as its central directory describes it.
struct ZipEntry: Hashable {
    let name: String
    let crc32: UInt32
    let uncompressedSize: UInt64
}

enum ZipDirectoryError: LocalizedError, Equatable {
    case notAZip
    case truncated
    case tooLarge
    /// The server answered a ranged request with the whole file, or refused it.
    case rangeUnsupported
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notAZip: return "The file is not a zip archive."
        case .truncated: return "The archive's directory is cut short."
        case .tooLarge: return "The archive's directory is implausibly large."
        case .rangeUnsupported: return "The host does not allow partial downloads."
        case .http(let status): return "The host answered with status \(status)."
        }
    }
}

enum ZipDirectory {

    /// How much of the end of the file the first read asks for. An end-of-
    /// central-directory record is 22 bytes plus a comment of at most 65,535,
    /// and in practice nearly all of that is the comment's absence.
    static let tailLength = 65_536

    /// A directory bigger than this is not an IPA. It bounds the second read,
    /// so a hostile or corrupt size field cannot ask for the whole file.
    static let maxDirectoryBytes: Int64 = 48 * 1_048_576

    /// Reads a ranged slice: `length` bytes starting at `offset`.
    typealias Reader = (_ offset: Int64, _ length: Int64) async throws -> Data

    /// The entries of the archive whose last `tail.count` bytes are `tail`.
    ///
    /// `read` is only called when the directory is not already inside the
    /// tail, which for most IPAs it is not.
    static func entries(totalLength: Int64,
                        tail: Data,
                        read: Reader) async throws -> [ZipEntry] {
        let tailBytes = [UInt8](tail)
        let tailStart = totalLength - Int64(tailBytes.count)

        guard let eocd = findEndOfCentralDirectory(in: tailBytes) else {
            throw ZipDirectoryError.notAZip
        }

        var count = UInt64(u16(tailBytes, eocd + 10))
        var size = UInt64(u32(tailBytes, eocd + 12))
        var offset = UInt64(u32(tailBytes, eocd + 16))

        // A field at its ceiling means the real value lives in the ZIP64
        // record. Large IPAs get here: a 4 GB archive overflows the 32-bit
        // offset, and an archive of more than 65,535 files overflows the
        // 16-bit count - which a localised app with its resources does.
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
            let locator = eocd - 20
            guard locator >= 0, u32(tailBytes, locator) == 0x0706_4b50 else {
                throw ZipDirectoryError.notAZip
            }
            let recordOffset = Int64(clamping: u64(tailBytes, locator + 8))
            let record: [UInt8]
            if recordOffset >= tailStart, recordOffset - tailStart + 56 <= Int64(tailBytes.count) {
                let start = Int(recordOffset - tailStart)
                record = Array(tailBytes[start..<start + 56])
            } else {
                record = [UInt8](try await read(recordOffset, 56))
            }
            guard record.count >= 56, u32(record, 0) == 0x0606_4b50 else {
                throw ZipDirectoryError.notAZip
            }
            count = u64(record, 32)
            size = u64(record, 40)
            offset = u64(record, 48)
        }

        guard Int64(clamping: size) <= maxDirectoryBytes else { throw ZipDirectoryError.tooLarge }
        let directoryOffset = Int64(clamping: offset)
        let directorySize = Int64(clamping: size)
        guard directoryOffset >= 0, directoryOffset + directorySize <= totalLength else {
            throw ZipDirectoryError.truncated
        }

        let directory: [UInt8]
        if directoryOffset >= tailStart {
            let start = Int(directoryOffset - tailStart)
            guard start + Int(directorySize) <= tailBytes.count else { throw ZipDirectoryError.truncated }
            directory = Array(tailBytes[start..<start + Int(directorySize)])
        } else {
            directory = [UInt8](try await read(directoryOffset, directorySize))
        }

        return try parse(directory: directory, expecting: count)
    }

    // MARK: Parsing

    /// The record is found from the end because the archive comment, which
    /// follows it, has a variable length. A candidate only counts when its own
    /// comment length reaches exactly to the end of the file - otherwise a
    /// comment that happens to contain the signature would be taken for it.
    private static func findEndOfCentralDirectory(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        var index = bytes.count - 22
        while index >= 0 {
            if u32(bytes, index) == 0x0605_4b50,
               index + 22 + Int(u16(bytes, index + 20)) == bytes.count {
                return index
            }
            index -= 1
        }
        return nil
    }

    static func parse(directory bytes: [UInt8], expecting count: UInt64) throws -> [ZipEntry] {
        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(count, 200_000)))
        var position = 0

        while position + 46 <= bytes.count, u32(bytes, position) == 0x0201_4b50 {
            let crc = u32(bytes, position + 16)
            var uncompressed = UInt64(u32(bytes, position + 24))
            let compressed32 = u32(bytes, position + 20)
            let nameLength = Int(u16(bytes, position + 28))
            let extraLength = Int(u16(bytes, position + 30))
            let commentLength = Int(u16(bytes, position + 32))
            let offset32 = u32(bytes, position + 42)

            let nameStart = position + 46
            let extraStart = nameStart + nameLength
            let next = extraStart + extraLength + commentLength
            guard next <= bytes.count else { throw ZipDirectoryError.truncated }

            // Real sizes of an oversized member are in the ZIP64 extra field,
            // in a fixed order, and only for the fields that overflowed.
            if uncompressed == 0xFFFF_FFFF {
                var cursor = extraStart
                let extraEnd = extraStart + extraLength
                while cursor + 4 <= extraEnd {
                    let id = u16(bytes, cursor)
                    let length = Int(u16(bytes, cursor + 2))
                    if id == 0x0001, cursor + 4 + 8 <= extraEnd {
                        // Uncompressed size comes first when it overflowed.
                        uncompressed = u64(bytes, cursor + 4)
                        break
                    }
                    cursor += 4 + length
                }
            }
            _ = (compressed32, offset32)

            let name = String(decoding: bytes[nameStart..<extraStart], as: UTF8.self)
            entries.append(ZipEntry(name: name, crc32: crc, uncompressedSize: uncompressed))
            position = next
        }

        // Fewer entries than promised means the directory was cut short;
        // more cannot happen because the loop is bounded by the data.
        if UInt64(entries.count) < count, count != 0xFFFF {
            throw ZipDirectoryError.truncated
        }
        return entries
    }

    // MARK: Little-endian reads

    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at])
            | UInt32(bytes[at + 1]) << 8
            | UInt32(bytes[at + 2]) << 16
            | UInt32(bytes[at + 3]) << 24
    }

    static func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        UInt64(u32(bytes, at)) | UInt64(u32(bytes, at + 4)) << 32
    }
}

// MARK: - Remote files

/// Reads a zip's directory over HTTP with ranged requests.
struct RemoteZipReader {

    var session: URLSession = .shared

    struct Result {
        let entries: [ZipEntry]
        let contentLength: Int64
        /// What was actually transferred, for the caller's own accounting.
        let bytesRead: Int64
    }

    func read(_ url: URL) async throws -> Result {
        var transferred: Int64 = 0

        // The first read doubles as the probe. It streams so that a server
        // which ignores `Range` and starts sending the whole file is caught on
        // its headers and dropped, rather than downloaded to find out.
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("bytes=-\(ZipDirectory.tailLength)", forHTTPHeaderField: "Range")
        // Ranges address the stored bytes, so a gzip layer on top would make
        // every offset below meaningless.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ZipDirectoryError.rangeUnsupported }
        guard http.statusCode == 206 else {
            throw http.statusCode == 200 || http.statusCode == 501
                ? ZipDirectoryError.rangeUnsupported
                : ZipDirectoryError.http(http.statusCode)
        }
        guard let total = Self.totalLength(from: http.value(forHTTPHeaderField: "Content-Range")) else {
            throw ZipDirectoryError.rangeUnsupported
        }

        var tail = Data()
        for try await byte in stream {
            tail.append(byte)
            if tail.count > ZipDirectory.tailLength { break }
        }
        transferred += Int64(tail.count)

        let entries = try await ZipDirectory.entries(totalLength: total, tail: tail) { offset, length in
            var ranged = URLRequest(url: url)
            ranged.timeoutInterval = 60
            ranged.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
            ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            // Range support was proven by the probe, so buffering is safe.
            let (data, response) = try await session.data(for: ranged)
            guard (response as? HTTPURLResponse)?.statusCode == 206 else {
                throw ZipDirectoryError.rangeUnsupported
            }
            transferred += Int64(data.count)
            return data
        }
        return Result(entries: entries, contentLength: total, bytesRead: transferred)
    }

    /// "bytes 1234-5678/9999" -> 9999.
    static func totalLength(from contentRange: String?) -> Int64? {
        guard let contentRange,
              let slash = contentRange.lastIndex(of: "/"),
              let total = Int64(contentRange[contentRange.index(after: slash)...]),
              total > 0 else { return nil }
        return total
    }
}
