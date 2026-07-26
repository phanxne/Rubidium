//
//  ZsignBridge.swift
//  Crucible
//
//  Swift face of the zsign C bridge.
//
//  Everything here runs off the Swift cooperative thread pool: a sign is a
//  single blocking C++ call that can occupy a thread for a minute or more, and
//  parking it on a cooperative thread would starve unrelated actors.
//

import Foundation

/// Accumulates zsign's output. One instance per signing run.
///
/// zsign's log is the only diagnostic that explains *why* a real-world sign
/// failed (bad entitlements, expired profile, cert/profile mismatch), so it is
/// retained in full and attached to the thrown error rather than summarised.
final class ZsignLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)? = nil) {
        self.onLine = onLine
    }

    fileprivate func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
        onLine?(line)
    }

    var allLines: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }

    var text: String {
        allLines.joined(separator: "\n")
    }

    /// zsign prefixes failures with ">>> ... failed" / "error:". Used to give the
    /// user a one-line cause above the full log.
    var likelyFailureReason: String? {
        let needles = ["error", "failed", "invalid", "expired", "mismatch", "cannot", "unable"]
        return allLines.reversed().first { line in
            let lowered = line.lowercased()
            return needles.contains { lowered.contains($0) }
        }?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ZsignBridgeError: LocalizedError {
    case signingFailed(code: Int32, log: ZsignLog)
    case archiveFailed(code: Int32, operation: String)
    case busy

    var errorDescription: String? {
        switch self {
        case .signingFailed(_, let log):
            if let reason = log.likelyFailureReason, !reason.isEmpty {
                return "Signing failed: \(reason)"
            }
            return "Signing failed. See the signing log for details."
        case .archiveFailed(let code, let operation):
            let detail = String(cString: crucible_zsign_error_string(code))
            return "\(operation) failed: \(detail)"
        case .busy:
            return "Another signing operation is already running."
        }
    }
}

// MARK: - C callback trampolines
//
// C function pointers cannot capture, so the Swift object travels through the
// `context` pointer as an unretained Unmanaged reference. Every call site keeps
// a strong reference alive for the duration of the C call.

private let logTrampoline: CRZLogCallback = { linePointer, context in
    guard let linePointer, let context else { return }
    Unmanaged<ZsignLog>.fromOpaque(context)
        .takeUnretainedValue()
        .append(String(cString: linePointer))
}

/// Box for archive progress so the C callback can reach a Swift closure.
private final class ArchiveProgressBox {
    let handler: (Double, String) -> Bool
    init(_ handler: @escaping (Double, String) -> Bool) { self.handler = handler }
}

private let progressTrampoline: CRZProgressCallback = { fraction, entry, context in
    guard let context else { return 0 }
    let box = Unmanaged<ArchiveProgressBox>.fromOpaque(context).takeUnretainedValue()
    let name = entry.map { String(cString: $0) } ?? ""
    // Non-zero cancels the operation in the C layer.
    return box.handler(fraction, name) ? 0 : 1
}

// MARK: - Bridge

enum ZsignBridge {

    /// Dedicated queue so a long sign never lands on the cooperative pool.
    private static let queue = DispatchQueue(label: "app.crucible.zsign", qos: .userInitiated)

    /// Runs zsign with `arguments` (excluding argv[0], which is added here).
    static func run(arguments: [String], log: ZsignLog) async throws {
        let code: Int32 = await withCheckedContinuation { continuation in
            queue.async {
                let argv = ["zsign"] + arguments
                let result = withArrayOfCStrings(argv) { pointers in
                    // argc counts argv[0]; the trailing NULL is not included.
                    crucible_zsign_run(Int32(argv.count),
                                       pointers,
                                       logTrampoline,
                                       Unmanaged.passUnretained(log).toOpaque())
                }
                continuation.resume(returning: result)
            }
        }

        switch code {
        case CRZOk.rawValue:        return
        case CRZErrorBusy.rawValue: throw ZsignBridgeError.busy
        default:                    throw ZsignBridgeError.signingFailed(code: code, log: log)
        }
    }

    /// Extracts a zip archive, preserving permissions and symlinks.
    /// `progress` returns `false` to cancel.
    static func unzip(archive: URL,
                      into destination: URL,
                      progress: ((Double, String) -> Bool)? = nil) async throws {
        try await runArchiveOperation(named: "Extract", progress: progress) { pointer, callback in
            crucible_unzip(archive.path, destination.path, callback, pointer)
        }
    }

    /// Zips the *contents* of `directory` into `archive`.
    /// For an IPA, pass the directory containing `Payload/`, not `Payload/` itself.
    static func zip(directory: URL,
                    to archive: URL,
                    compressionLevel: Int = 6,
                    progress: ((Double, String) -> Bool)? = nil) async throws {
        try await runArchiveOperation(named: "Compress", progress: progress) { pointer, callback in
            crucible_zip(directory.path, archive.path, Int32(compressionLevel), callback, pointer)
        }
    }

    private static func runArchiveOperation(
        named operation: String,
        progress: ((Double, String) -> Bool)?,
        body: @escaping (UnsafeMutableRawPointer?, CRZProgressCallback?) -> Int32
    ) async throws {
        let box = progress.map { ArchiveProgressBox($0) }

        let code: Int32 = await withCheckedContinuation { continuation in
            queue.async {
                let pointer = box.map { Unmanaged.passUnretained($0).toOpaque() }
                let result = body(pointer, box == nil ? nil : progressTrampoline)
                withExtendedLifetime(box) {}
                continuation.resume(returning: result)
            }
        }

        guard code == CRZOk.rawValue else {
            throw ZsignBridgeError.archiveFailed(code: code, operation: operation)
        }
    }
}

// MARK: - argv helper

/// Builds a NULL-terminated `char *const *` from Swift strings for the duration
/// of `body`. The pointers are invalid once `body` returns.
///
/// All strings are flattened into one NUL-separated buffer and the argv entries
/// are computed as offsets into it, so every pointer stays valid for the whole
/// call - taking pointers to per-string temporaries would dangle immediately.
private func withArrayOfCStrings<R>(_ strings: [String],
                                    _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    var storage: [CChar] = []
    var offsets: [Int] = []
    offsets.reserveCapacity(strings.count)

    for string in strings {
        offsets.append(storage.count)
        storage.append(contentsOf: string.utf8CString)   // utf8CString includes the NUL.
    }

    return storage.withUnsafeBufferPointer { buffer in
        let base = buffer.baseAddress!
        var pointers: [UnsafePointer<CChar>?] = offsets.map { UnsafePointer(base + $0) }
        pointers.append(nil)                             // argv must be NULL-terminated.
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
