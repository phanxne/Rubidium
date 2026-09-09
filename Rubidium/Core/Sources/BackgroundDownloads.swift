//
//  BackgroundDownloads.swift
//  Rubidium
//
//  The URLSession behind every IPA download, and the record that lets one
//  survive Rubidium being suspended or killed.
//
//  A background session is app-wide by construction: one identifier, one
//  delegate, no per-download session. That is the whole point - iOS keeps
//  transferring after Rubidium is suspended, and relaunches the app to hand
//  over a file that finished while it was dead - but it means a download
//  routinely outlives the view, the Task and the process that asked for it. So
//  everything needed to file the result away lives on disk in a
//  `DownloadRecord`, not in a closure.
//
//  Two consequences worth knowing before changing anything here:
//
//  1. Paths are rebuilt from the record's id rather than stored. The app
//     container's directory name changes between installs, so an absolute URL
//     written down in one launch can point nowhere in the next.
//
//  2. The finished file must be moved out of URLSession's temporary location
//     synchronously, inside the delegate callback. It is deleted the moment
//     that method returns.
//

import Foundation

// MARK: - Record

/// Everything needed to finish a download that started in an earlier launch.
struct DownloadRecord: Codable, Identifiable, Equatable {

    let id: UUID
    /// The repository's name for the listing, not the app's - see
    /// `AppDownloader.download(app:version:sourceName:into:)`.
    let appName: String
    let sourceName: String
    let bundleIdentifier: String
    let expectedSize: Int64
    let downloadURL: URL
    var startedAt: Date

    var directory: URL {
        Paths.downloads.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Where the finished transfer is moved to.
    var fileURL: URL { directory.appendingPathComponent("download.ipa") }

    /// Written when a transfer is cancelled or interrupted with enough state to
    /// pick it back up mid-file.
    var resumeDataURL: URL { directory.appendingPathComponent("resume.data") }
}

/// The on-disk list of downloads that have not been filed away yet.
enum DownloadRecordStore {

    private static var url: URL { Paths.downloads.appendingPathComponent("records.json") }

    static func load() -> [DownloadRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([DownloadRecord].self, from: data)) ?? []
    }

    static func save(_ records: [DownloadRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Session

/// The one background session, and the delegate iOS calls back into.
///
/// A singleton because a background session is one per identifier per process:
/// constructing a second one with the same identifier is a runtime error, and
/// constructing it lazily on first download would miss the callbacks iOS
/// delivers at launch for transfers that finished while the app was dead.
final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate {

    static let shared = BackgroundDownloadSession()

    private static let identifier = "com.rubidium.downloads"

    /// Bytes written so far, and the total the server declared.
    var onProgress: ((UUID, Int64, Int64) -> Void)?
    /// A transfer reached a terminal state. The URL is the moved file.
    var onFinished: ((UUID, Result<URL, Error>) -> Void)?

    /// Held from `handleEventsForBackgroundURLSession` until the session says
    /// it has delivered every callback it owes us. iOS watchdogs an app that
    /// never calls it back.
    private var systemCompletionHandler: (() -> Void)?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        // Wakes the app when a transfer finishes while it is not running.
        configuration.sessionSendsLaunchEvents = true
        // The user asked for this download and is watching a progress ring;
        // letting iOS defer it to a good moment for power is not what they
        // meant by Get.
        configuration.isDiscretionary = false
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private override init() { super.init() }

    /// Builds the session if it does not exist yet. Call once at launch: until
    /// something touches it, iOS has nowhere to deliver the callbacks for
    /// transfers that completed while the app was not running.
    func activate() { _ = session }

    func setSystemCompletionHandler(_ handler: @escaping () -> Void) {
        systemCompletionHandler = handler
        activate()
    }

    // MARK: Driving

    func start(_ record: DownloadRecord) {
        try? FileManager.default.createDirectory(at: record.directory,
                                                 withIntermediateDirectories: true)

        let task: URLSessionDownloadTask
        // Picking up mid-file where the server allows it, rather than paying
        // for the first 300MB twice.
        if let resumeData = try? Data(contentsOf: record.resumeDataURL) {
            try? FileManager.default.removeItem(at: record.resumeDataURL)
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: record.downloadURL)
            request.setValue("Rubidium", forHTTPHeaderField: "User-Agent")
            task = session.downloadTask(with: request)
        }

        // The only channel that survives a relaunch: task identifiers are
        // unique per session instance, this string is not.
        task.taskDescription = record.id.uuidString
        task.resume()
    }

    func cancel(_ id: UUID) {
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == id.uuidString {
                guard let download = task as? URLSessionDownloadTask else {
                    task.cancel()
                    continue
                }
                download.cancel { data in
                    guard let data else { return }
                    let directory = Paths.downloads
                        .appendingPathComponent(id.uuidString, isDirectory: true)
                    try? data.write(to: directory.appendingPathComponent("resume.data"),
                                    options: .atomic)
                }
            }
        }
    }

    /// The ids of transfers this session is still running, for a launch that
    /// needs to tell a live download from an abandoned record.
    func runningIDs() async -> Set<UUID> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { $0.taskDescription.flatMap(UUID.init(uuidString:)) })
    }

    // MARK: Delegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        onProgress?(id, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }

        let directory = Paths.downloads.appendingPathComponent(id.uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent("download.ipa")

        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            onFinished?(id, .failure(AppDownloadError.httpStatus(response.statusCode)))
            return
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            // Synchronously, here: `location` is gone the moment this returns.
            try FileManager.default.moveItem(at: location, to: destination)
            onFinished?(id, .success(destination))
        } catch {
            onFinished?(id, .failure(error))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error,
              let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }

        // An interrupted transfer hands back the state needed to resume it;
        // keeping that is the difference between a retry costing the rest of
        // the file and costing all of it.
        if let resumeData = (error as NSError)
            .userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            let directory = Paths.downloads.appendingPathComponent(id.uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory,
                                                     withIntermediateDirectories: true)
            try? resumeData.write(to: directory.appendingPathComponent("resume.data"),
                                  options: .atomic)
        }

        onFinished?(id, .failure(error))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = systemCompletionHandler
        systemCompletionHandler = nil
        DispatchQueue.main.async { handler?() }
    }
}
