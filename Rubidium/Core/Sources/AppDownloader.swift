//
//  AppDownloader.swift
//  Rubidium
//
//  Downloads an IPA from a repository into the Library as an unsigned original.
//
//  The transfer itself belongs to `BackgroundDownloadSession`, which is app-wide
//  and outlives this object: a download keeps running when Rubidium is
//  suspended, and finishes even if the app is killed, in which case iOS
//  relaunches it to hand the file over. What lives here is everything that
//  needs a running app - progress for the UI, validating that the bytes are
//  really an IPA, and filing the result into the Library.
//
//  So this type has two entry points, not one. `download` is the foreground
//  path a Get button awaits. `restore` is the launch path, which finds
//  transfers that finished - or died - while the app was not running and
//  finishes the job for them.
//

import Combine
import Foundation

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
        /// A job is only ever one of these, and only `downloading` is ever
        /// rendered. The other three exist to answer the caller that is
        /// awaiting `download(...)`; the job itself is dropped the moment it
        /// reaches one of them, so a row shows Get again rather than a
        /// lingering failure or a "downloaded" state of its own.
        enum State: Equatable {
            case downloading
            case finished(libraryItemID: UUID)
            case failed(String)
            /// The user stopped it. Distinct from `failed` because there is
            /// nothing to tell them: they did it deliberately a moment ago.
            case cancelled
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

    }

    @Published private(set) var jobs: [Job] = []

    /// Downloads that have not been filed into the Library yet, whether they
    /// are still running or waiting to be picked up after a relaunch.
    private var records: [DownloadRecord] = []

    /// Resumes the `download(...)` call that started a transfer. Absent for a
    /// transfer whose caller died with the process that made it.
    private var waiters: [UUID: CheckedContinuation<Job.State, Never>] = [:]

    /// Where a finished download is filed. Held rather than passed, because a
    /// background transfer can complete before any view has asked for one.
    private weak var library: LibraryStore?

    private let session = BackgroundDownloadSession.shared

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

    // MARK: Launch

    /// Wires the session up and adopts whatever it was doing while the app was
    /// away. Call once, as early as possible: until the session object exists,
    /// iOS has nowhere to deliver the callbacks it has been holding.
    func attach(library: LibraryStore) {
        self.library = library
        guard records.isEmpty else { return }

        session.onProgress = { [weak self] id, written, expected in
            Task { @MainActor in self?.progress(id, written: written, expected: expected) }
        }
        session.onFinished = { [weak self] id, result in
            Task { @MainActor in self?.finish(id, result: result) }
        }
        session.activate()

        records = DownloadRecordStore.load()
        Task { await restore() }
    }

    /// Sorts the records left over from an earlier launch into three piles:
    /// still running, finished while we were gone, and dead.
    private func restore() async {
        let running = await session.runningIDs()

        for record in records {
            if running.contains(record.id) {
                jobs.append(job(from: record, state: .downloading))
            } else if FileManager.default.fileExists(atPath: record.fileURL.path) {
                // Finished while the app was not running, or was killed
                // between the move and the import.
                jobs.append(job(from: record, state: .downloading))
                finish(record.id, result: .success(record.fileURL))
            } else if FileManager.default.fileExists(atPath: record.resumeDataURL.path) {
                // Interrupted with enough state to pick up mid-file, so pick
                // it up. Presenting this as a state the user has to clear was
                // the wrong call: they asked for a download, the bytes are
                // half here, and resuming spends less of their data than
                // making them start again would.
                jobs.append(job(from: record, state: .downloading))
                session.start(record)
            } else {
                discard(record.id)
            }
        }
    }

    private func job(from record: DownloadRecord, state: Job.State) -> Job {
        Job(id: record.id,
            appName: record.appName,
            sourceName: record.sourceName,
            bundleIdentifier: record.bundleIdentifier,
            fraction: 0,
            bytesWritten: 0,
            bytesExpected: record.expectedSize,
            state: state,
            startedAt: record.startedAt)
    }

    // MARK: Downloading

    /// Downloads a version and registers it in the Library as an unsigned original.
    @discardableResult
    func download(app: AltApp,
                  version: AltAppVersion,
                  sourceName: String,
                  into library: LibraryStore) async -> Job.State {

        self.library = library

        // `clearFinished()` had no caller anywhere, so every terminal job -
        // each one holding a completed or failed download's state - lived in
        // `jobs` for the process lifetime. Nothing reads a terminal job back
        // out of this array (every consumer only cares about `.downloading`),
        // so sweeping them here costs nothing and needed no UI wiring.
        clearFinished()

        // Only this listing's own previous job, not every job sharing its
        // bundle identifier - dropping a sibling mod's still-running job here
        // is the other half of the row-mixup this type exists to prevent.
        let previous = jobs.filter {
            $0.bundleIdentifier == app.bundleIdentifier
                && $0.appName == app.name
                && $0.sourceName == sourceName
        }

        // A job in `jobs` is a transfer the session is running right now
        // (terminal jobs were swept above), so it must not be started twice.
        let isRunning = previous.contains { $0.state == .downloading }

        // An interrupted transfer of this same listing is resumed rather than
        // started over - `BackgroundDownloadSession.start` picks the resume
        // data up if it is there. Looked up in `records`, not via `jobs`:
        // a failed transfer ends its job but keeps the record for its resume
        // data, so going through `jobs` never found it, created a second
        // record, and left the old one to auto-resume and import a duplicate
        // on the next launch.
        let sameListing: (DownloadRecord) -> Bool = {
            $0.bundleIdentifier == app.bundleIdentifier
                && $0.appName == app.name
                && $0.sourceName == sourceName
        }
        var existing = records.first { sameListing($0) && $0.downloadURL == version.downloadURL }
        if !isRunning {
            // Leftovers of this listing that cannot be resumed into this
            // request (a different build's URL) are dropped, not orphaned.
            for stale in records where sameListing(stale) && stale.id != existing?.id {
                discard(stale.id)
            }
        }
        if existing == nil, isRunning {
            existing = records.first { record in previous.contains { $0.id == record.id } }
        }
        jobs.removeAll { job in previous.contains { $0.id == job.id } }

        let record = existing ?? DownloadRecord(id: UUID(),
                                                appName: app.name,
                                                sourceName: sourceName,
                                                bundleIdentifier: app.bundleIdentifier,
                                                expectedSize: version.size,
                                                downloadURL: version.downloadURL,
                                                startedAt: Date())
        if existing == nil {
            records.append(record)
            DownloadRecordStore.save(records)
        }

        jobs.append(job(from: record, state: .downloading))
        // A second `start` for the same record would run two tasks over one
        // directory and one download.ipa; the running one just gets a new
        // waiter below.
        if !isRunning || existing == nil {
            session.start(record)
        }

        return await withCheckedContinuation { continuation in
            // Superseded, not dropped. Two Get buttons can point at the same
            // listing - a rail row, a search result and the detail page all
            // do - and both calls resolve to the same record, so assigning
            // over the previous waiter left the first caller awaiting a
            // continuation nothing would ever resume. An `InstallQueue` entry
            // waiting on that stalls the whole queue with no failure shown.
            waiters.removeValue(forKey: record.id)?.resume(returning: .cancelled)
            waiters[record.id] = continuation
        }
    }

    /// Stops a transfer, and forgets it immediately rather than waiting for
    /// the session's callback: the button under the user's finger has to go
    /// back to Get on the tap that stopped it, not a beat later.
    func cancel(_ job: Job) {
        session.cancel(job.id)
        jobs.removeAll { $0.id == job.id }
        // Resumed here rather than left to the session's callback. `cancel`
        // only reaches a task the session can still find, and after a relaunch
        // - or a transfer that finished a moment before the tap - there is no
        // task to cancel and therefore no `didCompleteWithError` to follow.
        // The caller would wait forever for a download the UI has already
        // forgotten. `finish` tolerates the waiter being gone.
        waiters.removeValue(forKey: job.id)?.resume(returning: .cancelled)
    }

    func dismiss(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.state != .downloading }
    }

    private func isResumable(_ id: UUID) -> Bool {
        guard let record = records.first(where: { $0.id == id }) else { return false }
        return FileManager.default.fileExists(atPath: record.resumeDataURL.path)
    }

    // MARK: Session callbacks

    private func progress(_ id: UUID, written: Int64, expected: Int64) {
        update(id) { job in
            job.bytesWritten = written
            if expected > 0 {
                job.bytesExpected = expected
                job.fraction = Double(written) / Double(expected)
            }
        }
    }

    private func finish(_ id: UUID, result: Result<URL, Error>) {
        guard let record = records.first(where: { $0.id == id }) else { return }

        let state: Job.State
        switch result {
        case .success(let file):
            // Nothing to file it into yet, so leave the record and the file
            // where they are and let `restore()` pick them up next launch.
            //
            // This has to return before the discard below, which would delete
            // the very directory the file is sitting in - the message said the
            // download would be imported next launch while the code threw it
            // away.
            guard library != nil else {
                jobs.removeAll { $0.id == id }
                waiters.removeValue(forKey: id)?
                    .resume(returning: .failed("The Library is not ready. "
                                             + "It will be imported on the next launch."))
                return
            }
            state = fileAway(record, file: file)
        case .failure(let error):
            state = (error as NSError).code == NSURLErrorCancelled
                ? .cancelled
                : .failed(error.localizedDescription)
        }

        // Every terminal state ends the job rather than becoming one. A row
        // has exactly two appearances - Get, or this download in progress -
        // and a finished, failed or cancelled transfer is not in progress.
        jobs.removeAll { $0.id == id }

        // A record only stops being needed once nothing can be resumed from
        // it: either it was filed away, or its resume data is gone too. A
        // cancellation is deliberate, so its partial file goes as well.
        if case .cancelled = state {
            discard(id)
        } else if case .finished = state {
            discard(id)
        } else if !isResumable(id) {
            discard(id)
        }

        waiters.removeValue(forKey: id)?.resume(returning: state)
    }

    /// Validates a finished transfer and hands it to the Library.
    private func fileAway(_ record: DownloadRecord, file: URL) -> Job.State {
        // `finish` has already returned for the case where there is no
        // Library, so this is unreachable rather than a second policy.
        guard let library else {
            return .failed("The Library is not ready. It will be imported on the next launch.")
        }

        // A repo pointing at an HTML error page will "download" fine, so
        // confirm it is really an IPA before it enters the Library.
        guard (try? IPAMetadataReader.read(ipa: file)) != nil else {
            try? FileManager.default.removeItem(at: file)
            return .failed(AppDownloadError.notAnIPA.localizedDescription)
        }

        do {
            // `record.appName` is the repository's name for this listing, not
            // the app's - "IGRocketRegram_1.0-b7_338.0.0" rather than
            // "Instagram". That is exactly why it is worth recording: it is
            // the only thing that later distinguishes this download from the
            // dozens of other mods sharing its bundle identifier.
            let item = try library.importIPA(from: file,
                                             sourceName: record.sourceName,
                                             sourceAppName: record.appName,
                                             // `file` lives in this record's
                                             // own directory, removed either
                                             // way - there is no reason to
                                             // also pay for a second
                                             // full-size copy.
                                             moveIfPossible: true)
            return .finished(libraryItemID: item.id)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Forgets a record and everything it owns on disk.
    private func discard(_ id: UUID) {
        if let record = records.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: record.directory)
        }
        records.removeAll { $0.id == id }
        DownloadRecordStore.save(records)
    }

    private func update(_ id: UUID, _ mutate: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[index])
    }
}
