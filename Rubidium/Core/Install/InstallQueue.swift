//
//  InstallQueue.swift
//  Rubidium
//
//  Runs a list of installs, from download to home screen, in two passes.
//
//  The handoff is strictly serial, and that is a property of iOS rather than a
//  simplification. `itms-services://` hands control to the system installer,
//  which means every install needs the user to come back to Rubidium and
//  confirm a prompt; there is exactly one local HTTPS server and exactly one
//  background assertion keeping it alive; and starting a second install while
//  the first is still transferring tears down the server the first one is
//  being read from. So the second pass waits for the previous install's grace
//  period to end - `InstallCoordinator.isServing` - before touching the next
//  entry.
//
//  The first pass is the reason for the split. Downloading and signing need
//  nobody watching, and they are the slow steps; doing them inline, between
//  one prompt and the next, meant the user tapped Install and then sat through
//  a download and a signature before the next prompt arrived. Staging
//  everything first means the second pass is prompts and nothing else - a
//  twelve-app rollover becomes twelve taps rather than twelve waits.
//
//  What that costs is disk. Every signed IPA now exists at once where the
//  interleaved order only ever held one, so staging checks for room before it
//  writes - see `hasRoomFor`.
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
        /// Signed, on disk, waiting its turn at the install prompt.
        case staged
        case installing
        case done
        case failed(String)

        var label: String {
            switch self {
            case .waiting:     return "Waiting"
            case .downloading: return "Downloading"
            case .signing:     return "Signing"
            case .staged:      return "Ready"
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
    /// The signed IPA staging produced, once there is one. Kept on the entry
    /// rather than in the run's own memory so a queue that was stopped between
    /// the two passes still knows what it already signed.
    var stagedItemID: UUID?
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

    /// Which pass a run is in.
    ///
    /// The distinction the screen exists to make: during staging nobody needs
    /// to be holding the phone, and during handing off somebody does.
    enum Phase { case idle, staging, installing, finished }

    var phase: Phase { Self.phase(entries: entries, isRunning: isRunning) }

    /// Split out pure so the thing the screen reads can be tested without a
    /// signer, a server or a certificate.
    static func phase(entries: [QueuedInstall], isRunning: Bool) -> Phase {
        guard isRunning else {
            if entries.isEmpty { return .idle }
            return entries.allSatisfy { $0.state.isTerminal } ? .finished : .idle
        }
        // Anything still to download or sign means the first pass is not done,
        // and the first pass is the one nobody has to watch.
        let staging = entries.contains { entry in
            switch entry.state {
            case .waiting, .downloading, .signing: return true
            default:                               return false
            }
        }
        return staging ? .staging : .installing
    }

    var remaining: Int { entries.filter { !$0.state.isTerminal }.count }
    var stagedCount: Int { entries.filter { $0.state == .staged }.count }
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

            // --------------------------------------------------------------
            // Pass one: stage. Nothing here needs the user, the server or the
            // foreground, and an entry that was already staged by a run that
            // stopped earlier is not signed twice.
            // --------------------------------------------------------------
            for entry in entries where !entry.state.isTerminal && entry.state != .staged {
                guard !Task.isCancelled else { return }
                currentID = entry.id
                await stage(entry, certificate: certificate, context: context)
            }

            // --------------------------------------------------------------
            // Pass two: hand off. One prompt at a time, each needing someone
            // to be looking at the phone.
            // --------------------------------------------------------------
            for entry in entries where entry.state == .staged {
                guard !Task.isCancelled else { return }
                currentID = entry.id
                await handOff(entry, context: context)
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
            // A staged entry has a signed IPA on disk that is still perfectly
            // installable; say so rather than letting it read as lost work.
            let staged = entries[index].state == .staged
            entries[index].state = .failed("Cancelled.")
            entries[index].detail = staged
                ? "Cancelled. The signed copy is in the Library."
                : "Cancelled."
        }
    }

    // MARK: Pass one - staging

    /// Resolves an entry down to an unsigned original and signs it, leaving a
    /// signed IPA in the Library and nothing handed to iOS.
    private func stage(_ entry: QueuedInstall,
                       certificate: StoredCertificate,
                       context: QueueContext) async {

        // Deliberately no wait on the server. Staging touches neither it nor
        // the foreground, so a grace period left over from somewhere else is
        // no reason to sit idle.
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

        // Already signed with this certificate, and signed since the options
        // last moved: the background stager or an earlier run of this queue
        // did the work, and doing it again costs minutes to produce the same
        // file.
        //
        // A resign or update must keep the installed identifier so iOS
        // replaces the app; a copy signed earlier under a randomized or custom
        // identifier would install alongside it, so it is not reusable here.
        if let existing = context.install.library.reusableSignature(
                of: item.id,
                certificateID: certificate.id,
                optionsChangedAt: context.options.lastChanged),
           existing.bundleIdentifier == options.bundleIdentifier || !requiresStableIdentifier(entry.origin) {

            setStaged(entry, signedItemID: existing.id, detail: "Already signed and ready")
            return
        }

        // Only the path that writes a new file needs room for it; reusing a
        // signature costs no disk, so it must not be refused for lack of space.
        guard hasRoomFor(item) else {
            fail(entry, "Not enough free space to sign this app.")
            return
        }

        set(entry, .signing, detail: "Signing with \(certificate.name)")

        let result = await context.installer.sign(item: item,
                                                  certificate: certificate,
                                                  options: options,
                                                  sourceName: item.sourceName,
                                                  context: context.install)
        // Signing does not observe cancellation, so the run may have been
        // cancelled while it was parked here; cancel() already recorded that.
        guard !Task.isCancelled else { return }
        switch result {
        case .failure(let error):
            fail(entry, error.message)
        case .success(let signed):
            setStaged(entry, signedItemID: signed.id)
        }
    }

    private func requiresStableIdentifier(_ origin: QueuedInstall.Origin) -> Bool {
        switch origin {
        case .resign, .update: return true
        case .build, .original: return false
        }
    }

    /// Whether there is room to write a signed copy of this original.
    ///
    /// Worth asking only because of the two-pass order: signing everything
    /// before installing anything means every signed IPA exists at once, where
    /// the old interleaved run only ever held one. A signature is roughly the
    /// size of its input, and saying so beforehand is a better failure than
    /// filling the volume in the middle of a rollover.
    private func hasRoomFor(_ item: LibraryItem) -> Bool {
        guard let available = try? Paths.signed
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage else {
            // No answer is not a no. Refusing to sign because the volume would
            // not say how full it is would be worse than trying.
            return true
        }
        return available > item.fileSize + Self.diskHeadroom
    }

    /// Left free after a signature, so the device is not driven to the edge.
    private static let diskHeadroom: Int64 = 200 * 1024 * 1024

    // MARK: Pass two - handing off

    /// Serves one staged IPA and asks iOS to install it.
    private func handOff(_ entry: QueuedInstall, context: QueueContext) async {
        guard let stagedItemID = entry.stagedItemID,
              let signed = context.install.library.item(id: stagedItemID),
              signed.fileExists else {
            fail(entry, "The signed IPA is no longer in the Library.")
            return
        }

        // Nothing may start while iOS is still reading the previous install
        // off the local server - see the note at the top of this file.
        await waitForServer(context.installer)
        guard !Task.isCancelled else { return }

        set(entry, .installing, detail: "Confirm the prompt on your home screen")

        // Installing an already-signed file rather than signing again: the
        // signature this entry was staged with is the one that should reach
        // the phone, and re-deriving it here would waste the whole first pass.
        let job = await context.installer.install(
            signed,
            context: context.install,
            deletingAfterInstall: context.options
                .options(forBundleIdentifier: entry.bundleIdentifier)
                .deleteSignedAfterInstall)

        if case .failed(let message) = job.stage {
            fail(entry, message)
            return
        }

        // The handoff is the last thing this app can observe - iOS reports no
        // completion - so "installed" here means the payload finished being
        // served, not that the user tapped Install.
        await waitForServer(context.installer)
        guard !Task.isCancelled else { return }

        // The wait spans the whole grace period, and the coordinator can fail
        // the job at its end ("iOS never asked for the install"). Report what
        // it recorded rather than assuming the handoff succeeded.
        if case .failed(let message) = job.stage {
            fail(entry, message)
            return
        }
        set(entry, .done, detail: "Handed to iOS")
    }

    // MARK: Downloading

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
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              !entries[index].state.isTerminal else { return }
        entries[index].state = state
        if !detail.isEmpty { entries[index].detail = detail }
    }

    private func setStaged(_ entry: QueuedInstall,
                           signedItemID: UUID,
                           detail: String = "Signed and ready to install") {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              !entries[index].state.isTerminal else { return }
        entries[index].stagedItemID = signedItemID
        entries[index].state = .staged
        entries[index].detail = detail
    }

    private func note(_ entry: QueuedInstall, _ detail: String) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].detail = detail
    }

    private func fail(_ entry: QueuedInstall, _ message: String) {
        set(entry, .failed(message), detail: message)
    }
}
