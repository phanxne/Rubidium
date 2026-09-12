//
//  InstallQueue.swift
//  Rubidium
//
//  Runs a list of installs one at a time, from download to home screen.
//
//  The queue is strictly serial, and that is a property of iOS rather than a
//  simplification. `itms-services://` hands control to the system installer,
//  which means every install needs the user to come back to Rubidium and
//  confirm a prompt; there is exactly one local HTTPS server and exactly one
//  background assertion keeping it alive; and starting a second install while
//  the first is still transferring tears down the server the first one is
//  being read from. So this waits for the previous install's grace period to
//  end - `InstallCoordinator.isServing` - before touching the next entry.
//
//  What it does buy is the unattended part: downloading and signing need
//  nobody, and those are the slow steps. A twelve-app rollover is twelve
//  prompts instead of twelve trips through the Library.
//

import Combine
import Foundation

/// One thing to install, and where its IPA is coming from.
struct QueuedInstall: Identifiable {

    enum Origin {
        /// A repository build that has not been downloaded yet.
        case build(BrowseApp, AltAppVersion)
        /// An unsigned original already in the Library.
        case original(UUID)
        /// An app Rubidium installed, to be signed again with a fresh
        /// certificate. Re-downloads its original if the Library no longer has
        /// one.
        case resign(InstalledApp)
        /// A newer build of something already installed. Downloads like a
        /// build and keeps its identifier like a re-sign - iOS decides
        /// "update" versus "second copy" purely on the bundle identifier, so
        /// letting this one be randomised would leave two of the app on the
        /// home screen and neither of them updated.
        case update(InstalledApp, BrowseApp, AltAppVersion)
    }

    enum State: Equatable {
        case waiting
        case downloading
        case signing
        case installing
        case done
        case failed(String)

        var label: String {
            switch self {
            case .waiting:     return "Waiting"
            case .downloading: return "Downloading"
            case .signing:     return "Signing"
            case .installing:  return "Installing"
            case .done:        return "Installed"
            case .failed:      return "Failed"
            }
        }

        var isTerminal: Bool {
            switch self {
            case .done, .failed: return true
            default: return false
            }
        }
    }

    let id = UUID()
    let displayName: String
    let bundleIdentifier: String
    let origin: Origin
    var state: State = .waiting
    /// The failure message, or what the current step is doing.
    var detail: String = ""
}

/// The stores a queue run needs on top of `InstallContext`.
@MainActor
struct QueueContext {
    let install: InstallContext
    let installer: InstallCoordinator
    let downloader: AppDownloader
    let sources: SourceStore
    let options: SigningOptionsStore
}

@MainActor
final class InstallQueue: ObservableObject {

    @Published private(set) var entries: [QueuedInstall] = []
    @Published private(set) var isRunning = false
    /// The entry currently being worked on, for a compact progress line.
    @Published private(set) var currentID: UUID?

    private var run: Task<Void, Never>?
    /// Bumped per run, so a finishing task can tell whether it is still the
    /// current one. See `start`.
    private var generation = 0

    var remaining: Int { entries.filter { !$0.state.isTerminal }.count }
    var failures: [QueuedInstall] { entries.filter { if case .failed = $0.state { return true } else { return false } } }
    var completed: Int { entries.filter { $0.state == .done }.count }

    // MARK: Building

    func replace(with entries: [QueuedInstall]) {
        guard !isRunning else { return }
        self.entries = entries
    }

    func append(_ entry: QueuedInstall) {
        // Guarded like its siblings. `start` iterates `entries` as it stood
        // when the loop began - it is a value type - so an entry appended
        // mid-run is never visited, and sits at `.waiting` forever while
        // `remaining` keeps counting it.
        guard !isRunning else { return }
        entries.append(entry)
    }

    func remove(_ entry: QueuedInstall) {
        guard !isRunning else { return }
        entries.removeAll { $0.id == entry.id }
    }

    func clear() {
        guard !isRunning else { return }
        entries.removeAll()
    }

    // MARK: Running

    func start(certificate: StoredCertificate, context: QueueContext) {
        guard !isRunning, !entries.isEmpty else { return }
        isRunning = true

        // Which run this is. A cancelled run is usually parked inside a long
        // await - signing a large IPA, or waiting on the server - and only
        // reaches its `defer` minutes later, by which time another run may
        // have started. Clearing the flags unconditionally there reported a
        // live queue as idle, which re-enabled `replace`/`remove`/`clear` and
        // let a second `start` run concurrently against the one local server.
        generation &+= 1
        let generation = self.generation

        run = Task { @MainActor in
            defer {
                // Only if this is still the live run; `return` is not allowed
                // out of a `defer`, hence the `if` rather than a guard.
                if generation == self.generation {
                    isRunning = false
                    currentID = nil
                    run = nil
                }
            }

            for entry in entries where !entry.state.isTerminal {
                guard !Task.isCancelled else { return }
                currentID = entry.id
                await install(entry, certificate: certificate, context: context)
            }
        }
    }

    func cancel() {
        run?.cancel()
        run = nil
        // Retires the generation as well, so the cancelled task's `defer`
        // knows it no longer owns these flags.
        generation &+= 1
        isRunning = false
        currentID = nil
        for index in entries.indices where !entries[index].state.isTerminal {
            entries[index].state = .failed("Cancelled.")
        }
    }

    // MARK: One entry

    private func install(_ entry: QueuedInstall,
                         certificate: StoredCertificate,
                         context: QueueContext) async {

        // Nothing may start while iOS is still reading the previous install
        // off the local server - see the note at the top of this file.
        await waitForServer(context.installer)
        guard !Task.isCancelled else { return }

        // Resolve the entry down to an unsigned original, downloading it if
        // that is what it takes.
        let item: LibraryItem
        switch entry.origin {
        case .original(let id):
            guard let existing = context.install.library.item(id: id), existing.fileExists else {
                fail(entry, "The original IPA is no longer in the Library.")
                return
            }
            item = existing

        case .build(let listing, let version):
            guard let downloaded = await download(entry, listing: listing,
                                                  version: version, context: context) else { return }
            item = downloaded

        case .update(_, let listing, let version):
            guard let downloaded = await download(entry, listing: listing,
                                                  version: version, context: context) else { return }
            item = downloaded

        case .resign(let app):
            if let id = app.libraryItemID,
               let existing = context.install.library.item(id: id),
               existing.fileExists {
                item = existing
            } else if let replacement = await redownloadOriginal(entry, for: app, context: context) {
                item = replacement
            } else {
                return
            }
        }

        guard !Task.isCancelled else { return }

        // ------------------------------------------------------------------
        // Sign and install
        // ------------------------------------------------------------------
        var options = context.options.options(forBundleIdentifier: entry.bundleIdentifier)
        // Keep the identifier stable, or iOS installs a second copy alongside
        // the existing app instead of replacing it.
        switch entry.origin {
        case .resign(let app), .update(let app, _, _):
            options.bundleIdentifier = app.bundleIdentifier
            options.randomizeBundleIdentifier = false
        case .build, .original:
            break
        }

        set(entry, .signing, detail: "Signing with \(certificate.name)")

        // Always the full sign-and-install path, even for a re-sign:
        // `InstallCoordinator.resign` re-derives the original from the install
        // record, which is the one thing that is wrong when the original had
        // to be downloaded again a moment ago.
        let job = await context.installer.signAndInstall(item: item,
                                                         certificate: certificate,
                                                         options: options,
                                                         sourceName: item.sourceName,
                                                         context: context.install)

        if case .failed(let message) = job.stage {
            fail(entry, message)
            return
        }

        set(entry, .installing, detail: "Confirm the prompt on your home screen")

        // The handoff is the last thing this app can observe - iOS reports no
        // completion - so "installed" here means the payload finished being
        // served, not that the user tapped Install.
        await waitForServer(context.installer)
        set(entry, .done, detail: "Handed to iOS")
    }

    /// Downloads a repository build and returns the unsigned original it
    /// became.
    private func download(_ entry: QueuedInstall,
                          listing: BrowseApp,
                          version: AltAppVersion,
                          context: QueueContext) async -> LibraryItem? {

        set(entry, .downloading, detail: version.displayVersion)

        let state = await context.downloader.download(app: listing.app,
                                                      version: version,
                                                      sourceName: listing.sourceName,
                                                      into: context.install.library)
        switch state {
        case .finished(let id):
            guard let item = context.install.library.item(id: id) else {
                fail(entry, "The download finished but is not in the Library.")
                return nil
            }
            return item
        case .failed(let message):
            fail(entry, message)
            return nil
        case .cancelled:
            fail(entry, "The download was stopped.")
            return nil
        case .downloading:
            fail(entry, "The download did not finish.")
            return nil
        }
    }

    /// Finds the app again in the repositories it came from, for a re-sign
    /// whose original was deleted.
    private func redownloadOriginal(_ entry: QueuedInstall,
                                    for app: InstalledApp,
                                    context: QueueContext) async -> LibraryItem? {

        let builds = context.sources.builds(forBundleIdentifier: app.bundleIdentifier)
        // Its own repository first: a build of the same app from somewhere
        // else is a different person's work, not a spare copy of this one.
        let preferred = builds.first { $0.sourceName == app.sourceName } ?? builds.first

        guard let listing = preferred,
              let version = listing.app.latestCompatibleVersion ?? listing.app.versions.first else {
            fail(entry, "The original IPA is gone and no repository still carries this app.")
            return nil
        }

        let item = await download(entry, listing: listing, version: version, context: context)

        // Say so rather than quietly installing a different build: the repo
        // may well have moved on since this was installed.
        if item != nil, let installedVersion = app.version,
           version.displayVersion != installedVersion {
            note(entry, "Re-downloaded \(version.displayVersion), was \(installedVersion).")
        }
        return item
    }

    // MARK: Waiting

    /// Blocks until the local server is free.
    ///
    /// Polled rather than awaited on a signal: the grace period is a timer the
    /// coordinator owns, and half a second of latency between one install
    /// ending and the next starting is invisible next to the prompt the user
    /// is about to be shown.
    private func waitForServer(_ installer: InstallCoordinator) async {
        while !Task.isCancelled, installer.isServing {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    // MARK: Entry state

    private func set(_ entry: QueuedInstall, _ state: QueuedInstall.State, detail: String = "") {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].state = state
        if !detail.isEmpty { entries[index].detail = detail }
    }

    private func note(_ entry: QueuedInstall, _ detail: String) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].detail = detail
    }

    private func fail(_ entry: QueuedInstall, _ message: String) {
        set(entry, .failed(message), detail: message)
    }
}
