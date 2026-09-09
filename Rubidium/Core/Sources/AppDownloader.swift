//
//  AppDownloader.swift
//  Rubidium
//
//  Downloads an IPA from a repository into the Library as an unsigned original.
//
//  Uses a download task with a delegate rather than the async data APIs: these
//  files run to hundreds of megabytes, so progress reporting is required and
//  buffering the whole body in memory is not acceptable.
//

import Combine
import Foundation

// MARK: - Low-level downloader

/// One download, bridging URLSession's delegate callbacks to async/await.
private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {

    private var continuation: CheckedContinuation<URL, Error>?
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let destination: URL
    private let lock = NSLock()
    private var didFinish = false
    private lazy var session = URLSession(configuration: .default,
                                          delegate: self,
                                          delegateQueue: nil)
    private var task: URLSessionDownloadTask?

    init(destination: URL, onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            var request = URLRequest(url: url)
            request.setValue("Rubidium", forHTTPHeaderField: "User-Agent")
            let task = session.downloadTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Resumes the continuation exactly once. URLSession can deliver both a
    /// completion and an error, and resuming twice traps.
    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard !didFinish else { lock.unlock(); return }
        didFinish = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        session.invalidateAndCancel()

        switch result {
        case .success(let url): continuation?.resume(returning: url)
        case .failure(let error): continuation?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // The temporary file is deleted as soon as this method returns, so it
        // has to be moved synchronously here.
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            finish(.failure(AppDownloadError.httpStatus(response.statusCode)))
            return
        }

        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }
}

enum AppDownloadError: LocalizedError {
    case httpStatus(Int)
    case notAnIPA
    case cancelled

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            if code == 404 {
                return "The download URL returned 404. The repository's link is broken or the release was removed."
            }
            return "The download failed with HTTP \(code)."
        case .notAnIPA:
            return "The downloaded file is not a valid IPA."
        case .cancelled:
            return "Download cancelled."
        }
    }
}

// MARK: - Coordinator

@MainActor
final class AppDownloader: ObservableObject {

    struct Job: Identifiable, Equatable {
        enum State: Equatable {
            case downloading
            case finished(libraryItemID: UUID)
            case failed(String)
        }

        let id: UUID
        let appName: String
        let sourceName: String
        let bundleIdentifier: String
        var fraction: Double
        var bytesWritten: Int64
        var bytesExpected: Int64
        var state: State
        /// When the transfer began, which is the only thing needed on top of
        /// the byte counts to turn them into a time.
        var startedAt = Date()

        /// Seconds left at the average rate so far, or nil while there is not
        /// yet enough of a transfer to divide by.
        ///
        /// Averaged rather than instantaneous on purpose: a per-callback rate
        /// swings wildly enough that the label would flicker between numbers
        /// that are each individually plausible and collectively useless.
        var estimatedSecondsRemaining: TimeInterval? {
            guard bytesExpected > 0, bytesWritten > 0 else { return nil }
            let elapsed = Date().timeIntervalSince(startedAt)
            guard elapsed > 1 else { return nil }
            let rate = Double(bytesWritten) / elapsed
            guard rate > 0 else { return nil }
            return Double(bytesExpected - bytesWritten) / rate
        }
    }

    @Published private(set) var jobs: [Job] = []

    private var downloads: [UUID: FileDownload] = [:]

    /// A bundle identifier alone does not identify a listing - dozens of
    /// distinctly-named mods routinely share one, so keying on it let one
    /// mod's download progress render on every other mod's row and, worse,
    /// dropped a still-running job from `jobs` the moment a second mod of the
    /// same app started downloading. Matching on the full (repository,
    /// listing name, bundle identifier) triple, the same one
    /// `LibraryStore.unsignedOriginals` matches downloads against, is what
    /// makes a job belong to the listing that started it and no other.
    func job(forListing listingName: String, sourceName: String, bundleIdentifier: String) -> Job? {
        jobs.first {
            $0.bundleIdentifier == bundleIdentifier
                && $0.appName == listingName
                && $0.sourceName == sourceName
        }
    }

    var activeCount: Int {
        jobs.filter { $0.state == .downloading }.count
    }

    /// Downloads a version and registers it in the Library as an unsigned original.
    @discardableResult
    func download(app: AltApp,
                  version: AltAppVersion,
                  sourceName: String,
                  into library: LibraryStore) async -> Job.State {

        // `clearFinished()` had no caller anywhere, so every terminal job -
        // each one holding a completed or failed download's state - lived in
        // `jobs` for the process lifetime. Nothing reads a terminal job back
        // out of this array (every consumer only cares about `.downloading`),
        // so sweeping them here costs nothing and needed no UI wiring.
        clearFinished()

        let jobID = UUID()
        // Only this listing's own previous job, not every job sharing its
        // bundle identifier - dropping a sibling mod's still-running job here
        // is the other half of the row-mixup this type exists to prevent.
        jobs.removeAll {
            $0.bundleIdentifier == app.bundleIdentifier
                && $0.appName == app.name
                && $0.sourceName == sourceName
        }
        jobs.append(Job(id: jobID,
                        appName: app.name,
                        sourceName: sourceName,
                        bundleIdentifier: app.bundleIdentifier,
                        fraction: 0,
                        bytesWritten: 0,
                        bytesExpected: version.size,
                        state: .downloading))

        // Download into a scratch location; the Library owns the final name.
        let scratch = Paths.makeScratchDirectory(name: "download-\(jobID.uuidString)")
        let temporary = scratch.appendingPathComponent("download.ipa")

        let download = FileDownload(destination: temporary) { [weak self] fraction, written, expected in
            Task { @MainActor in
                self?.update(jobID) { job in
                    job.fraction = fraction
                    job.bytesWritten = written
                    if expected > 0 { job.bytesExpected = expected }
                }
            }
        }
        downloads[jobID] = download

        defer {
            downloads[jobID] = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        do {
            let file = try await download.start(url: version.downloadURL)

            // A repo pointing at an HTML error page will "download" fine, so
            // confirm it is really an IPA before it enters the Library.
            guard (try? IPAMetadataReader.read(ipa: file)) != nil else {
                throw AppDownloadError.notAnIPA
            }

            // `app.name` is the repository's name for this listing, not the
            // app's - "IGRocketRegram_1.0-b7_338.0.0" rather than "Instagram".
            // That is exactly why it is worth recording: it is the only thing
            // that later distinguishes this download from the dozens of other
            // mods sharing its bundle identifier.
            let item = try library.importIPA(from: file,
                                             sourceName: sourceName,
                                             sourceAppName: app.name,
                                             // `file` is this download's own
                                             // scratch copy, removed by the
                                             // `defer` below either way -
                                             // there is no reason to also pay
                                             // for a second full-size copy.
                                             moveIfPossible: true)
            let state = Job.State.finished(libraryItemID: item.id)
            update(jobID) { $0.state = state }
            return state
        } catch {
            let message = (error as NSError).code == NSURLErrorCancelled
                ? AppDownloadError.cancelled.localizedDescription
                : error.localizedDescription
            let state = Job.State.failed(message)
            update(jobID) { $0.state = state }
            return state
        }
    }

    func cancel(_ job: Job) {
        downloads[job.id]?.cancel()
    }

    func dismiss(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.state != .downloading }
    }

    private func update(_ id: UUID, _ mutate: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[index])
    }
}
