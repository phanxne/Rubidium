//
//  BuildInspector.swift
//  Rubidium
//
//  Reads what is inside builds, lazily, politely, and once.
//
//  Describing a build by its contents costs a download: about 2% of the IPA,
//  which is 1.8 MB for YouTube and far less for most apps. That is worth it
//  and not worth doing carelessly, so this:
//
//  - runs two reads at a time. Measured against a real host, six at once got
//    connections reset;
//  - retries a reset a couple of times with backoff, since those are transient;
//  - remembers a host that refuses ranged reads (GitHub release assets answer
//    501) and stops asking it, rather than failing the same way thirty times;
//  - waits on a cellular or Low Data connection until told otherwise, because
//    two megabytes a build across a hundred builds is a data plan's worth;
//  - caches every result on disk, so a build is only ever read once.
//
//  Nothing here is a guess. A build it cannot read stays unread and says so.
//

import Foundation
import Network

@MainActor
final class BuildInspector: ObservableObject {

    static let shared = BuildInspector()

    /// A build to read: where it is, and the size its repository declared for
    /// it - which is also what tells a cached result that the file has since
    /// been replaced.
    struct Target: Hashable {
        let url: URL
        let declaredSize: Int64
    }

    enum State: Equatable {
        case idle
        case reading(done: Int, total: Int)
        /// Held back because the connection is cellular or constrained.
        case pausedOnMeteredNetwork(builds: Int, estimatedBytes: Int64)
        /// Everything that could be read has been.
        case finished(unreadable: Int)
    }

    /// Keyed by download URL.
    @Published private(set) var fingerprints: [String: BuildFingerprint] = [:]
    @Published private(set) var state: State = .idle

    /// Whether builds are read at all. Off, nothing is fetched and every build
    /// is described by its listing alone.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "prefs.inspectBuilds") as? Bool ?? true
    }

    private static let maxConcurrent = 2
    /// What a directory read costs relative to the file: measured at 1.8% on a
    /// 137 MB IPA and 1.95% on a 99 MB one.
    private static let costShare = 0.02

    private struct CacheEntry: Codable {
        let declaredSize: Int64
        let fingerprint: BuildFingerprint
    }

    private var cache: [String: CacheEntry] = [:]
    private var task: Task<Void, Never>?
    private var heldBack: [Target] = []
    private var allowsMetered = false
    private var isMetered = false
    /// False until the network monitor has reported once. Until then whether
    /// the connection is cellular is unknown, and "not metered" is not the
    /// same thing as "not known yet" - guessing the latter as the former reads
    /// megabytes on a data plan the first time the sheet opens each launch.
    private var pathKnown = false
    private var waitingForPath: [Target]?
    private var skips = Skips()
    private let monitor = NWPathMonitor()

    /// What not to ask again, and until when.
    ///
    /// Remembered on disk because without it every open of the sheet repeated
    /// the same sixty requests, each answered the same way. A host that refuses
    /// ranged reads is not going to change its mind by tomorrow, so that is
    /// kept for a week; a one-off failure - a reset, a timeout - for an hour.
    private struct Skips: Codable {
        var urls: [String: Date] = [:]
        var hosts: [String: Date] = [:]
    }
    private static let refusalLifetime: TimeInterval = 7 * 24 * 3600
    private static let failureLifetime: TimeInterval = 3600

    /// Not the shared session: a ranged read must never be answered from, or
    /// written to, a cache that does not know the response is partial.
    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = maxConcurrent
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    init() {
        loadCache()
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive || path.isConstrained
            Task { @MainActor in
                guard let self else { return }
                self.isMetered = metered
                self.pathKnown = true
                // A request that arrived before the answer was held for it.
                if let waiting = self.waitingForPath {
                    self.waitingForPath = nil
                    self.inspect(waiting)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.rubidium.buildinspector.path"))
    }

    // MARK: Public

    /// Reads whichever of `targets` has not been read, and publishes each
    /// result as it lands.
    func inspect(_ targets: [Target]) {
        guard Self.isEnabled else {
            state = .idle
            return
        }
        task?.cancel()

        // A size that changed means the file did: its old fingerprint no
        // longer describes it.
        for target in targets {
            let key = target.url.absoluteString
            if let entry = cache[key], entry.declaredSize != target.declaredSize {
                cache[key] = nil
                fingerprints[key] = nil
            }
        }

        let pending = targets.filter { cache[$0.url.absoluteString] == nil && !isSkipped($0) }
        let unreadable = targets.filter { cache[$0.url.absoluteString] == nil && isSkipped($0) }.count

        guard !pending.isEmpty else {
            state = .finished(unreadable: unreadable)
            return
        }

        guard pathKnown else {
            waitingForPath = targets
            state = .idle
            return
        }

        if isMetered && !allowsMetered {
            heldBack = pending
            let bytes = Int64(Double(pending.reduce(0) { $0 + $1.declaredSize }) * Self.costShare)
            state = .pausedOnMeteredNetwork(builds: pending.count, estimatedBytes: bytes)
            return
        }

        heldBack = []
        run(pending, alreadyUnreadable: unreadable)
    }

    /// The user's say-so to read over a metered connection.
    func allowMeteredNetwork() {
        allowsMetered = true
        let waiting = heldBack
        heldBack = []
        if !waiting.isEmpty { inspect(waiting) }
    }

    /// Stops reading, e.g. when the sheet that wanted the answer is gone.
    /// Whatever has landed stays cached.
    func cancel() {
        task?.cancel()
        task = nil
        heldBack = []
        waitingForPath = nil
        if case .reading = state { state = .idle }
    }

    // MARK: Reading

    private enum Outcome {
        case read(BuildFingerprint)
        case refusedRanges
        case failed
    }

    private func run(_ pending: [Target], alreadyUnreadable: Int) {
        state = .reading(done: 0, total: pending.count)

        task = Task { [weak self] in
            var done = 0
            var unreadable = alreadyUnreadable
            var sinceSave = 0

            await withTaskGroup(of: (Target, Outcome).self) { group in
                var iterator = pending.makeIterator()
                var running = 0

                @MainActor func next() -> Target? {
                    while let candidate = iterator.next() {
                        // Skipped, not failed: it has already been said no to.
                        if self?.isSkipped(candidate) == true {
                            unreadable += 1
                            done += 1
                            continue
                        }
                        return candidate
                    }
                    return nil
                }

                while running < Self.maxConcurrent, let target = next() {
                    group.addTask { (target, await Self.read(target)) }
                    running += 1
                }

                for await (target, outcome) in group {
                    running -= 1
                    guard let self, !Task.isCancelled else {
                        group.cancelAll()
                        break
                    }

                    done += 1
                    switch outcome {
                    case .read(let fingerprint):
                        self.store(fingerprint, for: target)
                        sinceSave += 1
                    case .refusedRanges:
                        self.skip(target, hostToo: true)
                        unreadable += 1
                    case .failed:
                        self.skip(target, hostToo: false)
                        unreadable += 1
                    }

                    self.state = .reading(done: done, total: pending.count)
                    if sinceSave >= 10 { self.saveCache(); sinceSave = 0 }

                    if let more = next() {
                        group.addTask { (more, await Self.read(more)) }
                        running += 1
                    }
                }
            }

            guard let self else { return }
            self.saveCache()
            if !Task.isCancelled { self.state = .finished(unreadable: unreadable) }
        }
    }

    /// One build. Transient failures are retried; a refusal of ranged reads
    /// and a client error are not, because asking again cannot change them.
    private nonisolated static func read(_ target: Target) async -> Outcome {
        var delay: UInt64 = 1_500_000_000

        for attempt in 0..<3 {
            if Task.isCancelled { return .failed }
            do {
                let result = try await RemoteZipReader(session: session).read(target.url)
                guard let fingerprint = BuildFingerprint.make(entries: result.entries,
                                                              contentLength: result.contentLength)
                else { return .failed }
                return .read(fingerprint)
            } catch let error as ZipDirectoryError {
                switch error {
                case .rangeUnsupported: return .refusedRanges
                case .notAZip, .tooLarge, .truncated: return .failed
                case .http(let status) where (400..<500).contains(status): return .failed
                case .http: break
                }
            } catch {
                // A reset or timeout: worth another go.
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: delay)
                delay *= 2
            }
        }
        return .failed
    }

    private func store(_ fingerprint: BuildFingerprint, for target: Target) {
        let key = target.url.absoluteString
        cache[key] = CacheEntry(declaredSize: target.declaredSize, fingerprint: fingerprint)
        fingerprints[key] = fingerprint
        skips.urls[key] = nil
    }

    private func isSkipped(_ target: Target) -> Bool {
        let now = Date()
        if let until = skips.urls[target.url.absoluteString], until > now { return true }
        if let host = target.url.host, let until = skips.hosts[host], until > now { return true }
        return false
    }

    private func skip(_ target: Target, hostToo: Bool) {
        let now = Date()
        if hostToo {
            let until = now.addingTimeInterval(Self.refusalLifetime)
            skips.urls[target.url.absoluteString] = until
            if let host = target.url.host { skips.hosts[host] = until }
        } else {
            skips.urls[target.url.absoluteString] = now.addingTimeInterval(Self.failureLifetime)
        }
    }

    // MARK: Persistence

    private static var cacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rubidium", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("BuildIndex.json")
    }

    private static var skipsURL: URL {
        cacheURL.deletingLastPathComponent().appendingPathComponent("BuildSkips.json")
    }

    private func loadCache() {
        if let data = try? Data(contentsOf: Self.skipsURL),
           let decoded = try? JSONDecoder().decode(Skips.self, from: data) {
            // Expired entries are dropped on the way in rather than carried.
            let now = Date()
            skips = Skips(urls: decoded.urls.filter { $0.value > now },
                          hosts: decoded.hosts.filter { $0.value > now })
        }
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data)
        else { return }
        cache = decoded
        fingerprints = decoded.mapValues(\.fingerprint)
    }

    private func saveCache() {
        let snapshot = cache
        let skipSnapshot = skips
        let url = Self.cacheURL
        let skipsURL = Self.skipsURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
            if let data = try? JSONEncoder().encode(skipSnapshot) {
                try? data.write(to: skipsURL, options: .atomic)
            }
        }
    }
}
