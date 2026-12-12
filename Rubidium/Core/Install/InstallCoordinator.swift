//
//  InstallCoordinator.swift
//  Rubidium
//
//  Drives one install: sign → serve → hand off to iOS.
//
//  Two things about this pipeline are worth understanding before changing it.
//
//  1. The handoff is one-way. `itms-services://` transfers control to the
//     system installer; there is no completion callback, no error channel and
//     no way to ask whether the install succeeded. Everything after the open()
//     is inference.
//
//  2. The server must outlive the handoff. Opening the URL backgrounds
//     Rubidium, and a backgrounded app stops being scheduled - which would kill
//     the very server the installer is downloading from. A background task
//     assertion buys roughly 30 seconds of continued execution. That is enough
//     for a loopback transfer of most IPAs, but it is a real ceiling, not a
//     safety margin, and a very large payload on a slow device can lose the
//     race. The UI says so rather than pretending the install is guaranteed.
//

import Combine
import Foundation
import UIKit

// MARK: - Job

@MainActor
final class InstallJob: ObservableObject, Identifiable {

    enum Stage: Equatable {
        case queued
        case signing
        case serving
        case awaitingSystem
        case handedOff
        case failed(String)

        var label: String {
            switch self {
            case .queued:         return "Queued"
            case .signing:        return "Signing"
            case .serving:        return "Preparing install"
            case .awaitingSystem: return "Waiting for iOS"
            #if targetEnvironment(simulator)
            case .handedOff:      return "Installed"
            #else
            case .handedOff:      return "Handed off"
            #endif
            case .failed:         return "Failed"
            }
        }

        var isTerminal: Bool {
            switch self {
            case .handedOff, .failed: return true
            default: return false
            }
        }
    }

    let id = UUID()
    let displayName: String

    @Published private(set) var stage: Stage = .queued
    @Published private(set) var fraction: Double = 0
    @Published private(set) var detail: String = ""
    @Published private(set) var logLines: [String] = []
    /// Seconds the server will stay up for the system to finish downloading.
    @Published private(set) var serverGraceRemaining: Int = 0
    /// Where this device is serving the install from, when it is, so the
    /// person can open it in Safari and see whether anything on the phone
    /// can reach it.
    @Published fileprivate(set) var servedURL: URL?

    init(displayName: String) {
        self.displayName = displayName
    }

    var logText: String { logLines.joined(separator: "\n") }

    fileprivate func set(stage: Stage) {
        self.stage = stage

        // The one choke point every install passes through, which is what
        // keeps a success and a failure from ever drifting onto the same
        // pattern. An install is also the moment the user has most likely
        // looked away, so it is the one thing here worth a tap.
        switch stage {
        case .handedOff: Haptics.outcome(.success)
        case .failed:    Haptics.outcome(.error)
        default:         break
        }
    }
    fileprivate func set(fraction: Double, detail: String) {
        self.fraction = fraction
        self.detail = detail
    }
    fileprivate func log(_ line: String) { logLines.append(line) }
    fileprivate func set(grace: Int) { serverGraceRemaining = grace }
}

// MARK: - Coordinator

/// The stores an install needs.
///
/// Passed per call rather than held, so the coordinator can be created as a
/// plain `@StateObject` without depending on the initialization order of the
/// other stores. Views already hold all four in the environment.
@MainActor
struct InstallContext {
    let tls: TLSIdentityStore
    let certificates: CertificateStore
    let library: LibraryStore
    let installed: InstalledStore
    /// Resolves the option's tweak IDs to dylibs on disk.
    let tweaks: TweakStore
}

/// The names and URLs of one install.
///
/// One random identifier names both the manifest and the package, as Feather's
/// `<uuid>.plist` and `<uuid>.ipa` do, so that nothing a previous attempt left
/// in the installer's memory can be mistaken for this one.
struct InstallEndpoints {

    let id = UUID().uuidString
    let hostname: String

    var manifestName: String { "\(id).plist" }
    var ipaName: String { "\(id).ipa" }

    func url(_ name: String, port: UInt16) -> URL? {
        URL(string: "https://\(hostname):\(port)/\(name)")
    }

    func payload(serving ipa: URL, manifest: Data = Data()) -> ServedPayload {
        ServedPayload(manifest: manifest,
                      ipaURL: ipa,
                      ipaName: ipaName,
                      manifestName: manifestName,
                      displayImage: InstallIcon.png(side: InstallIcon.displaySide),
                      fullSizeImage: InstallIcon.png(side: InstallIcon.fullSide))
    }
}

@MainActor
final class InstallCoordinator: ObservableObject {

    /// How long the server stays up after handoff.
    ///
    /// This was 25 seconds, chosen to fall just inside the ~30 that a background
    /// task is granted. It is longer now because the process no longer depends on
    /// a background task: `InstallKeepAlive` holds it open, so what limits an
    /// install is only how long a person takes over the prompt and how long a big
    /// IPA takes to move. Five minutes covers both, and the countdown can still be
    /// extended.
    private static let serverGraceSeconds = 300

    /// How long to keep serving after iOS has read the whole IPA, in case it
    /// comes back for a range it missed.
    private static let tailAfterDelivery: TimeInterval = 5

    /// How long to wait for iOS to ask for the manifest at all before calling
    /// the install a non-starter. The prompt is shown within seconds of the
    /// handoff, so a minute is generous.
    private static let patienceForTheManifest: TimeInterval = 60

    @Published private(set) var jobs: [InstallJob] = []

    /// True from the moment the local server starts until its grace period
    /// ends. There is exactly one server, so this is what a queue waits on
    /// before starting the next install - a job reaching `.handedOff` is not
    /// enough, because iOS may still be transferring from us.
    @Published private(set) var isServing = false

    private let server = LocalHTTPSServer()

    /// What iOS has asked this install's server for so far.
    var delivery: LocalHTTPSServer.Delivery { server.delivery }
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var graceTimer: Task<Void, Never>?

    /// When the current grace period is due to end, as wall-clock time.
    ///
    /// The countdown itself cannot be trusted to finish. Handing off to iOS
    /// backgrounds this app, and a backgrounded app is suspended as soon as
    /// its assertion runs out - which stops the timer mid-count. Comparing
    /// against a deadline means the time spent suspended still counts, so the
    /// server is torn down on the next activation rather than staying up for
    /// the rest of the app's life.
    private var graceDeadline: Date?
    /// The job that started the server, so an orphaned one can be recognised.
    private var servingJobID: UUID?
    /// The install record written at handoff, still waiting to be corroborated
    /// or withdrawn. See `reportDelivery(to:)`.
    /// `previous` is what the row held before this attempt overwrote it, when the
    /// app was already recorded; a failed attempt puts that back rather than
    /// deleting an app that is still on the device.
    private var pendingRecord: (store: InstalledStore, id: UUID, previous: InstalledApp?)?
    private var foregroundObserver: AnyCancellable?

    init() {
        // The only moment this app is guaranteed to be running again after a
        // handoff. See `reconcileServing`.
        foregroundObserver = NotificationCenter.default
            .publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.reconcileServing() }
            }
    }

    var activeJob: InstallJob? {
        jobs.first { !$0.stage.isTerminal }
    }

    /// Tears down a server that has outlived the handoff it was started for.
    ///
    /// Without this the app could reach a state it never left: the listener
    /// still open, `isServing` still true, and every subsequent install
    /// refused with "another install is still in progress" until the app was
    /// force-quit. Seen on device - the grace countdown was interrupted by
    /// suspension and never ran its tail, and nothing else ever stops the
    /// server.
    ///
    /// Called on every activation, and again before the guards that consult
    /// `server.isRunning`, so a stale listener is cleared rather than
    /// inherited.
    func reconcileServing() {
        guard server.isRunning || isServing else {
            graceDeadline = nil
            servingJobID = nil
            return
        }

        if let deadline = graceDeadline {
            if Date() >= deadline {
                // The countdown's own tail never ran - suspension froze it, and
                // stopping the server cancels it - so do what that tail does:
                // say what iOS did, resolve the pending record, then tear down.
                let owner = servingJobID.flatMap { id in jobs.first { $0.id == id } }
                finishGracePeriod(job: owner)
            }
            return
        }

        // Serving with no grace period means a handoff is still in flight.
        // That is only legitimate while the job that started it is still
        // working; anything else is a leak.
        guard let owner = servingJobID,
              let job = jobs.first(where: { $0.id == owner }),
              !job.stage.isTerminal else {
            stopServing()
            return
        }
    }

    /// Makes the server available to `job`, taking it over from a previous install
    /// that is only lingering. False when it is not available, with `job` already
    /// failed to say why.
    ///
    /// There is one server and one grace timer, and starting a second server
    /// cancels the first and every connection it has - so a transfer iOS is in the
    /// middle of must be left alone. But refusing on `server.isRunning` alone
    /// refused far more than that: the server stays up through its whole grace
    /// window after a handoff, and an install that iOS began and the person
    /// cancelled, or that failed, leaves it up for minutes with nothing
    /// transferring. Every retry in that time was told an install was already
    /// running when none was. That is taken over now instead.
    private func claimServer(for job: InstallJob) -> Bool {
        // Clears a listener left behind by a handoff that never came back, so a
        // stale one is recovered from instead of blocking every install until
        // the app is force-quit.
        reconcileServing()
        guard server.isRunning || isServing else { return true }

        if server.delivery.isTransferring {
            let message = "Another install is still being downloaded. Wait for it to finish "
                        + "before starting a new one."
            job.log(message)
            job.set(stage: .failed(message))
            return false
        }

        // Let the previous install say what became of it - it withdraws a row
        // that never reached the device - and then end it.
        let previous = servingJobID.flatMap { id in jobs.first { $0.id == id } }
        reportDelivery(to: previous)
        stopServing()
        job.log("Replaced the previous install, which was no longer transferring.")
        return true
    }

    /// Re-checks the claim immediately before the server is started, with no
    /// await in between. The claim made at the top of an install is stale by the
    /// time signing finishes, and `LocalHTTPSServer.start()` begins by stopping
    /// whatever another install had running.
    private func reclaimServer(for job: InstallJob) throws {
        if claimServer(for: job) { return }
        if case .failed(let message) = job.stage { throw SigningFailure(message: message) }
        throw SigningFailure(message: "Another install is still in progress.")
    }

    func dismiss(_ job: InstallJob) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.stage.isTerminal }
    }

    // MARK: Entry points

    /// Signs an unsigned original and installs it.
    @discardableResult
    func signAndInstall(item: LibraryItem,
                        certificate: StoredCertificate,
                        options: SigningOptions,
                        sourceName: String? = nil,
                        context: InstallContext,
                        onStart: ((InstallJob) -> Void)? = nil) async -> InstallJob {

        let tls = context.tls
        let library = context.library
        let installed = context.installed

        let job = InstallJob(displayName: item.displayName)
        jobs.append(job)
        // The run is only returned once it is over, and signing alone takes
        // seconds. Handing the job out now lets the caller show its progress
        // the whole way through.
        onStart?(job)

        // There is exactly one server and exactly one grace timer, and
        // starting a second one calls `LocalHTTPSServer.start()`, which
        // begins with `stop()` - cancelling the listener and every live
        // connection. A job that reached `.handedOff` is done as far as
        // `activeJob` is concerned, but iOS may still be mid-transfer for the
        // rest of its grace window, so `server.isRunning` - true from the
        // moment serving starts until the grace period actually ends - is
        // the signal that covers that window too.
        // Clears a listener left behind by a handoff that never came back,
        // so a stale one is recovered from instead of blocking every install
        // until the app is force-quit.
        guard claimServer(for: job) else { return job }

        // Fetched before the guard, not after it: there is exactly one
        // certificate and it is not the user's to supply, so "not configured
        // yet" is a thing to fix silently rather than an error to report.
        // The simulator never serves anything, so it needs no certificate.
        #if !targetEnvironment(simulator)
        await tls.ensureCertificate()

        guard tls.isConfigured else {
            job.log("The install certificate could not be fetched.")
            job.set(stage: .failed(TLSIdentityError.notConfigured.localizedDescription))
            return job
        }
        #endif

        // ------------------------------------------------------------------
        // Sign
        // ------------------------------------------------------------------
        job.set(stage: .signing)

        let output: SignedOutput
        do {
            output = try await runSigner(
                item: item,
                certificate: certificate,
                options: options,
                context: context,
                onLogLine: { [weak job] line in job?.log(line) },
                onProgress: { [weak job] fraction, detail in
                    job?.set(fraction: fraction * 0.8, detail: detail)
                })
        } catch {
            job.log("")
            job.log("FAILED: \(error.localizedDescription)")
            job.set(stage: .failed(error.localizedDescription))
            return job
        }

        let outputIPA = output.url
        let bundleIdentifier = output.bundleIdentifier
        let version = output.version
        let title = output.title

        // Record the signed output so it is visible in the Library even if the
        // install itself fails.
        let signedItem = try? library.registerSigned(fileURL: outputIPA,
                                                     displayName: title,
                                                     bundleIdentifier: bundleIdentifier,
                                                     version: version,
                                                     originalItemID: item.id,
                                                     certificateID: certificate.id,
                                                     sourceName: sourceName ?? item.sourceName)

        // With no Library record nothing can ever clean this file up, so this
        // call owns it: removed on every failure below, and after the grace
        // period on success.
        let discardUnrecorded = {
            if signedItem == nil { try? FileManager.default.removeItem(at: outputIPA) }
        }

        // ------------------------------------------------------------------
        // Serve
        // ------------------------------------------------------------------
        job.set(stage: .serving)
        job.set(fraction: 0.85, detail: "Starting local server")

        guard !bundleIdentifier.isEmpty else {
            let message = "The signed app has no bundle identifier, so no install manifest "
                        + "can be built."
            job.log(message)
            job.set(stage: .failed(message))
            discardUnrecorded()
            return job
        }

        #if targetEnvironment(simulator)
        let installedInSimulator = await installInSimulator(
            ipa: outputIPA, bundleIdentifier: bundleIdentifier, version: version, title: title,
            job: job, installed: installed, sourceName: sourceName ?? item.sourceName,
            certificateID: certificate.id, libraryItemID: item.id)
        if installedInSimulator, let signedItem, options.deleteSignedAfterInstall {
            library.delete(signedItem)
        }
        if !installedInSimulator { discardUnrecorded() }
        return job
        #endif

        do {
            let handoff = try await startServing(ipa: outputIPA,
                                                 bundleIdentifier: bundleIdentifier,
                                                 version: version,
                                                 title: title,
                                                 tls: tls,
                                                 job: job)

            job.set(stage: .awaitingSystem)
            job.set(fraction: 0.95, detail: "Asking iOS to install")

            beginBackgroundAssertion()
            let opened = await hand(handoff)

            guard opened else {
                let message = "iOS refused to open the install URL."
                job.log(message)
                job.set(stage: .failed(message))
                endBackgroundAssertion()
                stopServing()
                discardUnrecorded()
                return job
            }

            job.log("Handed off to the system installer.")
            job.set(stage: .handedOff)
            job.set(fraction: 1, detail: "Confirm the prompt on your home screen")

            // The handoff is the last thing this app can *observe*, but not
            // the last thing it can learn: the row goes in unconfirmed, and
            // what iOS does with the payload decides whether it stays.
            let previousRow = installed.app(withBundleIdentifier: bundleIdentifier)
            let recordID = installed.record(bundleIdentifier: bundleIdentifier,
                                            displayName: title,
                                            version: version,
                                            sourceName: sourceName ?? item.sourceName,
                                            certificateID: certificate.id,
                                            libraryItemID: item.id)
            pendingRecord = (installed, recordID, previousRow)

            startGracePeriod(job: job)

            if let signedItem {
                if options.deleteSignedAfterInstall {
                    // Deleted after the grace period, not now - the installer is
                    // still reading the file.
                    scheduleSignedCleanup(signedItem, in: library)
                }
            } else {
                scheduleFileCleanup(outputIPA)
            }
        } catch {
            job.log("FAILED: \(error.localizedDescription)")
            job.set(stage: .failed(error.localizedDescription))
            endBackgroundAssertion()
            stopServing()
            discardUnrecorded()
        }

        return job
    }

    // MARK: Signing

    /// Why a staged signature produced nothing installable.
    ///
    /// A type rather than a bare string because `Result` wants an `Error`, and
    /// the one thing every caller does with it is show it to somebody.
    struct SigningFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// What a successful signature produced, before anything is done with it.
    private struct SignedOutput {
        let url: URL
        let bundleIdentifier: String
        let version: String
        let title: String
    }

    /// Runs the signer and interprets what it hands back.
    ///
    /// Shared by the path that serves the file immediately and the one that
    /// only stages it, so the two cannot drift on what a signed IPA is called,
    /// versioned or identified as.
    private func runSigner(item: LibraryItem,
                           certificate: StoredCertificate,
                           options: SigningOptions,
                           context: InstallContext,
                           onLogLine: @escaping @MainActor (String) -> Void,
                           onProgress: @escaping @MainActor (Double, String) -> Void)
        async throws -> SignedOutput {

        let signedURL = Paths.signed.appendingPathComponent("\(UUID().uuidString).ipa")

        let material = try context.certificates.material(for: certificate)
        var effective = options
        // The manifest's bundle-identifier must match the signed app exactly,
        // so a dry run cannot produce something installable.
        effective.dryRun = false

        let request = SigningRequest(
            inputIPA: item.fileURL,
            outputIPA: signedURL,
            certificate: material,
            options: effective,
            // Resolved here rather than inside the service: the tweak library
            // is main-actor state and SigningService is not.
            injectedDylibs: context.tweaks.dylibs(for: effective.injectedTweakIDs),
            elleKit: effective.replaceSubstrateWithElleKit
                ? context.tweaks.elleKit?.dylibURLs.first
                : nil)

        let result = try await SigningService.shared.sign(
            request,
            onLogLine: { line in Task { @MainActor in onLogLine(line) } },
            progress: { update in
                Task { @MainActor in onProgress(update.fraction, update.detail) }
            })

        guard let outputIPA = result.outputIPA else { throw SigningError.outputMissing }

        return SignedOutput(url: outputIPA,
                            bundleIdentifier: result.resolvedBundleIdentifier
                                ?? result.originalBundleIdentifier
                                ?? item.bundleIdentifier
                                ?? "",
                            version: result.version ?? item.version ?? "1.0",
                            title: result.displayName ?? item.displayName)
    }

    /// Signs an original into the Library and stops there.
    ///
    /// The half of `signAndInstall` that needs nobody watching, split out so a
    /// batch can do all of it up front. Interleaving the two - sign, hand off,
    /// sign, hand off - makes the user wait through a download and a signature
    /// between every prompt; signing everything first turns a rollover into a
    /// run of prompts with nothing but the transfer between them.
    ///
    /// It is also the only shape of this work that could ever run while
    /// Rubidium is not on screen. UIKit refuses to open a URL from the
    /// background, so the handoff never can.
    func sign(item: LibraryItem,
              certificate: StoredCertificate,
              options: SigningOptions,
              sourceName: String? = nil,
              context: InstallContext,
              onProgress: @escaping @MainActor (Double, String) -> Void = { _, _ in })
        async -> Result<LibraryItem, SigningFailure> {

        let output: SignedOutput
        do {
            output = try await runSigner(item: item,
                                         certificate: certificate,
                                         options: options,
                                         context: context,
                                         onLogLine: { _ in },
                                         onProgress: onProgress)
        } catch {
            return .failure(SigningFailure(message: error.localizedDescription))
        }

        guard !output.bundleIdentifier.isEmpty else {
            return .failure(SigningFailure(
                message: "The signed app has no bundle identifier, so no install manifest "
                       + "can be built."))
        }

        // Where `signAndInstall` can tolerate a failed insert - it still holds
        // the file it just wrote and serves from that - a staged signature is
        // only ever reachable through the Library. A record that did not go in
        // is a file nothing will find again, so it goes back out.
        guard let signed = try? context.library.registerSigned(
                fileURL: output.url,
                displayName: output.title,
                bundleIdentifier: output.bundleIdentifier,
                version: output.version,
                originalItemID: item.id,
                certificateID: certificate.id,
                sourceName: sourceName ?? item.sourceName) else {

            try? FileManager.default.removeItem(at: output.url)
            return .failure(SigningFailure(
                message: "The signed IPA could not be recorded in the Library."))
        }

        return .success(signed)
    }

    /// Re-signs an installed app from its retained original and reinstalls it.
    @discardableResult
    func resign(_ app: InstalledApp,
                certificate: StoredCertificate,
                options: SigningOptions,
                context: InstallContext) async -> InstallJob? {

        guard let itemID = app.libraryItemID,
              let item = context.library.item(id: itemID),
              item.fileExists else {

            let job = InstallJob(displayName: app.displayName)
            jobs.append(job)
            job.set(stage: .failed(
                "The original IPA for \(app.displayName) is no longer in the Library, so it "
                + "cannot be re-signed. Download it again from its repository."))
            return job
        }

        var resignOptions = options
        // Keep the identifier stable, or iOS installs a second copy alongside
        // the existing one instead of updating it.
        resignOptions.bundleIdentifier = app.bundleIdentifier
        resignOptions.randomizeBundleIdentifier = false

        return await signAndInstall(item: item,
                                    certificate: certificate,
                                    options: resignOptions,
                                    sourceName: app.sourceName,
                                    context: context)
    }

    /// Serves and installs an already-signed IPA straight from the Library,
    /// without re-signing it. Tapping a Signed item should offer to install
    /// it, not just export the raw file - re-signing an already-signed IPA
    /// would also be wrong, since it would strip the signature that was just
    /// produced and re-derive a fresh one from scratch.
    ///
    /// `deletingAfterInstall` is the signing option of the same name, which
    /// only the sign-and-install path could honour while this one was the
    /// Library's export button. A staged queue installs through here, so it
    /// has to be able to honour it too.
    @discardableResult
    func install(_ item: LibraryItem,
                 context: InstallContext,
                 deletingAfterInstall: Bool = false) async -> InstallJob {
        let job = InstallJob(displayName: item.displayName)
        jobs.append(job)

        // See the matching guard in `signAndInstall` - one server, one grace
        // timer, and `server.isRunning` covers the grace window a terminal
        // `.handedOff` job stage does not.
        // Clears a listener left behind by a handoff that never came back,
        // so a stale one is recovered from instead of blocking every install
        // until the app is force-quit.
        guard claimServer(for: job) else { return job }

        #if !targetEnvironment(simulator)
        await context.tls.ensureCertificate()

        guard context.tls.isConfigured else {
            job.log("The install certificate could not be fetched.")
            job.set(stage: .failed(TLSIdentityError.notConfigured.localizedDescription))
            return job
        }
        #endif

        guard item.fileExists else {
            let message = "The signed IPA is no longer in the Library."
            job.log(message)
            job.set(stage: .failed(message))
            return job
        }

        guard let bundleIdentifier = item.bundleIdentifier, !bundleIdentifier.isEmpty else {
            let message = "This signed app has no bundle identifier, so no install manifest "
                        + "can be built."
            job.log(message)
            job.set(stage: .failed(message))
            return job
        }

        #if targetEnvironment(simulator)
        let installedInSimulator = await installInSimulator(
            ipa: item.fileURL, bundleIdentifier: bundleIdentifier,
            version: item.version ?? "1.0", title: item.displayName,
            job: job, installed: context.installed, sourceName: item.sourceName,
            certificateID: item.certificateID, libraryItemID: item.originalItemID)
        if installedInSimulator, deletingAfterInstall { context.library.delete(item) }
        return job
        #endif

        job.set(stage: .serving)
        job.set(fraction: 0.1, detail: "Starting local server")

        do {
            let version = item.version ?? "1.0"
            let handoff = try await startServing(ipa: item.fileURL,
                                                 bundleIdentifier: bundleIdentifier,
                                                 version: version,
                                                 title: item.displayName,
                                                 tls: context.tls,
                                                 job: job)

            job.set(stage: .awaitingSystem)
            job.set(fraction: 0.9, detail: "Asking iOS to install")

            beginBackgroundAssertion()
            let opened = await hand(handoff)

            guard opened else {
                let message = "iOS refused to open the install URL."
                job.log(message)
                job.set(stage: .failed(message))
                endBackgroundAssertion()
                stopServing()
                return job
            }

            job.log("Handed off to the system installer.")
            job.set(stage: .handedOff)
            job.set(fraction: 1, detail: "Confirm the prompt on your home screen")


            let previousRow = context.installed.app(withBundleIdentifier: bundleIdentifier)
            let recordID = context.installed.record(bundleIdentifier: bundleIdentifier,
                                                    displayName: item.displayName,
                                                    version: version,
                                                    sourceName: item.sourceName,
                                                    certificateID: item.certificateID,
                                                    libraryItemID: item.originalItemID)
            pendingRecord = (context.installed, recordID, previousRow)

            startGracePeriod(job: job)

            if deletingAfterInstall {
                // After the grace period, not now - the installer is still
                // reading the file.
                scheduleSignedCleanup(item, in: context.library)
            }
        } catch {
            job.log("FAILED: \(error.localizedDescription)")
            job.set(stage: .failed(error.localizedDescription))
            endBackgroundAssertion()
            stopServing()
        }

        return job
    }

    // MARK: Simulator

    #if targetEnvironment(simulator)
    /// The simulator's stand-in for serve-and-hand-off: `sim-installd` on the
    /// Mac checks the IPA as installd would and installs it on this simulator.
    /// Unlike the real handoff, it answers, so the row is confirmed or never
    /// written.
    private func installInSimulator(ipa: URL,
                                    bundleIdentifier: String,
                                    version: String,
                                    title: String,
                                    job: InstallJob,
                                    installed: InstalledStore,
                                    sourceName: String?,
                                    certificateID: UUID?,
                                    libraryItemID: UUID?) async -> Bool {
        job.set(stage: .awaitingSystem)
        job.set(fraction: 0.9, detail: "Installing in the simulator")
        do {
            let result = try await SimulatorInstall.install(
                ipa: ipa, bundleIdentifier: bundleIdentifier, version: version, title: title,
                log: { [weak job] line in job?.log(line) })
            for line in result.log { job.log(line) }
            guard result.ok else {
                job.log("FAILED: \(result.message)")
                job.set(stage: .failed(result.message))
                return false
            }
            let id = installed.record(bundleIdentifier: bundleIdentifier,
                                      displayName: title,
                                      version: version,
                                      sourceName: sourceName,
                                      certificateID: certificateID,
                                      libraryItemID: libraryItemID)
            installed.confirm(id: id)
            job.log(result.message)
            job.set(stage: .handedOff)
            job.set(fraction: 1, detail: result.message)
            return true
        } catch {
            job.log("FAILED: \(error.localizedDescription)")
            job.set(stage: .failed(error.localizedDescription))
            return false
        }
    }
    #endif

    // MARK: Serving

    /// What to give iOS, and how.
    struct Handoff {
        let url: URL
        /// Semi Local: the URL is a page for Safari to load, which redirects to
        /// the install link. Fully Local: it is the install link itself.
        let inSafari: Bool
    }

    /// Starts the server for the chosen method and returns what to open.
    func startServing(ipa: URL,
                              bundleIdentifier: String,
                              version: String,
                              title: String,
                              tls: TLSIdentityStore,
                              job: InstallJob) async throws -> Handoff {
        switch InstallMethod.current {
        case .fullyLocal:
            let choice = await LocalAddress.chooseFullyLocalHost()
            for note in choice.notes { job.log(note) }
            let host = choice.host
            let identity = try await tls.identity(forHost: host)
            let endpoints = InstallEndpoints(hostname: host)

            // Start with a placeholder manifest to learn the port, then fill in
            // the real one. The manifest must contain absolute URLs including the
            // port, which is only assigned once the listener is ready.
            // Claimed again here: the awaits above, and the signing before this
            // call, were long enough for another install to have started
            // serving, and `start` cancels whatever is listening.
            try reclaimServer(for: job)
            let port = try await server.start(identity: identity,
                                              payload: endpoints.payload(serving: ipa))
            isServing = true
            servingJobID = job.id

            guard let ipaURL = endpoints.url(endpoints.ipaName, port: port),
                  let manifestURL = endpoints.url(endpoints.manifestName, port: port),
                  let manifest = ManifestBuilder.make(
                      bundleIdentifier: bundleIdentifier,
                      bundleVersion: version,
                      title: title,
                      ipaURL: ipaURL,
                      displayImageURL: endpoints.url(ServedPayload.displayImageName, port: port),
                      fullSizeImageURL: endpoints.url(ServedPayload.fullSizeImageName, port: port)),
                  let installURL = ManifestBuilder.installURL(manifestURL: manifestURL)
            else {
                throw LocalServerError.noPortAssigned
            }

            server.updatePayload(endpoints.payload(serving: ipa, manifest: manifest))
            job.log("Serving \(manifestURL.absoluteString)")
            job.servedURL = manifestURL
            return Handoff(url: installURL, inSafari: false)

        case .semiLocal:
            // Plain HTTP, the IPA only: the manifest is built by the configured
            // endpoint and points here. There is no certificate in this mode for
            // the phone to distrust, which is the point of it.
            guard let endpoint = InstallMethod.manifestEndpoint else {
                throw LocalServerError.manifestEndpointMissing
            }
            let id = UUID().uuidString
            let address = LocalAddress.forInstall()
            let ipaName = "\(id).ipa"

            try reclaimServer(for: job)
            let port = try await server.start(
                identity: nil,
                payload: ServedPayload(manifest: Data(), ipaURL: ipa, ipaName: ipaName))
            isServing = true
            servingJobID = job.id

            var payload = ServedPayload(manifest: Data(), ipaURL: ipa, ipaName: ipaName)

            guard let ipaURL = URL(string: "http://\(address):\(port)/\(ipaName)"),
                  let pageURL = URL(string: "http://\(address):\(port)\(payload.installPagePath)"),
                  let installURL = ManifestBuilder.externalInstallURL(
                      endpoint: endpoint,
                      bundleIdentifier: bundleIdentifier,
                      name: title,
                      version: version,
                      ipaURL: ipaURL)
            else {
                throw LocalServerError.noPortAssigned
            }

            payload.installPage = ManifestBuilder.installPage(redirectingTo: installURL)
            server.updatePayload(payload)

            job.log("Serving \(ipaURL.absoluteString)")
            job.log("The manifest comes from \(endpoint.host ?? endpoint.absoluteString), which is sent "
                  + "this app's identifier, name and version and the address above.")
            return Handoff(url: pageURL, inSafari: true)
        }
    }

    private func hand(_ handoff: Handoff) async -> Bool {
        if handoff.inSafari { return InstallSafari.present(handoff.url) }
        return await UIApplication.shared.open(handoff.url)
    }

    // MARK: Pre-flight
    //
    // There is none, on purpose. This used to resolve the hostname and then
    // handshake with the server before asking iOS to install, so as to explain a
    // failure in advance. Feather does neither: it starts its server, opens the
    // install URL and reports what happens. The check was this app's own, it
    // reported a transient "Network is down" as an untrusted certificate, and it
    // could stop an install that would have worked. What iOS actually did is
    // reported after the handoff - see `reportDelivery`. The handshake check
    // remains on Settings › Installation, where somebody asks for it.

    // MARK: Server lifetime

    /// Keeps the server alive while the system downloads, counting down so the
    /// user can see how long they have.
    private func startGracePeriod(job: InstallJob) {
        graceTimer?.cancel()
        let started = Date()
        var deadline = started.addingTimeInterval(TimeInterval(Self.serverGraceSeconds))
        graceDeadline = deadline
        graceTimer = Task { @MainActor [weak self, weak job] in
            // Driven by the deadline rather than by counting sleeps: a
            // suspended app does not tick, and on resume the remaining time
            // has to reflect the wall clock, not where the count left off.
            while !Task.isCancelled {
                // The long deadline exists for a slow person or a big IPA, not
                // as something to wait out. Once iOS has the whole file there is
                // nothing left to serve, and if it has not so much as asked for
                // the manifest after a minute it is not going to.
                if let delivery = self?.server.delivery {
                    if delivery.payloadRequests > 0 { InstallSafari.dismiss() }
                    if delivery.payloadCompleted {
                        deadline = min(deadline, Date().addingTimeInterval(Self.tailAfterDelivery))
                    } else if !delivery.started,
                              Date().timeIntervalSince(started) > Self.patienceForTheManifest {
                        deadline = min(deadline, Date())
                    }
                    self?.graceDeadline = deadline
                }

                let remaining = Int(deadline.timeIntervalSinceNow.rounded(.up))
                guard remaining > 0 else { break }
                job?.set(grace: remaining)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }

            // Only a countdown that ran to completion may tear anything down.
            // A cancelled one is being replaced: `extendGracePeriod` cancels
            // this task and immediately starts another, and falling through
            // here would stop the server and end the background assertion the
            // replacement had just committed to holding - so "Give it more
            // time" would kill the transfer it exists to rescue.
            guard !Task.isCancelled else { return }

            self?.finishGracePeriod(job: job)
        }
    }

    /// The end of a grace period, however it is reached: the countdown running
    /// out, or the app coming back after the deadline passed while suspended.
    /// Reports before it stops, because `stopServing` cancels the countdown and
    /// would otherwise take the report with it.
    private func finishGracePeriod(job: InstallJob?) {
        job?.set(grace: 0)
        reportDelivery(to: job)
        stopServing()
    }

    /// Extends the grace period, for when a large payload is still transferring.
    func extendGracePeriod(for job: InstallJob) {
        beginBackgroundAssertion()
        startGracePeriod(job: job)
    }

    /// What to say when iOS never so much as asked for anything.
    ///
    /// The install failed to start, and what to try depends on how the phone was
    /// meant to reach this app. Both Fully Local and Semi Local with "Use
    /// 127.0.0.1" reach it through the loopback address, and a phone on which that
    /// address cannot be reached - seen on a device where Semi Local worked
    /// through the network address while every loopback route failed - cannot
    /// install through either. That is worth saying, because the person is
    /// otherwise left looking at a certificate that was never the problem.
    static func neverStartedMessage(method: InstallMethod, usesLoopback: Bool) -> String {
        let base = "iOS never asked for the install, so it did not start."
        switch (method, usesLoopback) {
        case (.fullyLocal, true):
            return base + " Fully Local reaches this app through 127.0.0.1, which some phones "
                 + "cannot do - a VPN, a content blocker or a private DNS profile is the usual "
                 + "reason. If Semi Local installs on this phone, that is what this is: switch "
                 + "Install Method in Settings › Installation."
        case (.fullyLocal, false):
            return base + " The system installer could not open a connection to this phone's own "
                 + "network address either - a VPN, a content blocker or a private DNS profile "
                 + "on this phone is the usual reason. Try with it switched off, or use Semi Local "
                 + "in Settings › Installation."
        case (.semiLocal, true):
            return base + " \"Use 127.0.0.1\" is on, and this phone may not be able to reach "
                 + "itself that way. Turn it off in Settings › Installation so the app is "
                 + "reached through the phone's network address instead."
        case (.semiLocal, false):
            return base + " Check that the install prompt was not dismissed, and try again."
        }
    }

    /// Says on the job what iOS actually fetched, now that the window has
    /// closed.
    ///
    /// Until this existed, "Handed off to iOS" was the last word on every
    /// install, successful or not - the app asked iOS to install something and
    /// then reported its own request back to the user as an outcome. The
    /// server knows better: an installer that never fetched the manifest never
    /// started, and that is a failure worth naming rather than leaving the user
    /// waiting for a prompt that is not coming.
    private func reportDelivery(to job: InstallJob?) {
        let delivery = server.delivery
        let record = pendingRecord
        pendingRecord = nil

        guard delivery.started else {
            // Fully Local ignores the 127.0.0.1 preference, so it must not be
            // blamed for it either.
            let message = Self.neverStartedMessage(
                method: InstallMethod.current,
                usesLoopback: InstallMethod.current == .semiLocal && InstallMethod.usesLoopback)
            // What the server itself saw, since "iOS never asked" covers two
            // different things: it never connected, or it connected and left.
            for line in Self.connectionEvidence(delivery) { job?.log(line) }
            job?.log(message)
            job?.set(stage: .failed(message))
            // Positive evidence of a non-install, so the row goes rather than
            // sitting in the Installed list as something that is on the device.
            if let record { Self.undoRecord(record) }
            Self.logLoopbackCheck(to: job)
            return
        }

        let megabytes = Double(delivery.bytesSent) / 1_048_576
        job?.log(String(format: "iOS fetched the manifest and read %.1f MB.", megabytes))

        if delivery.payloadWasRead {
            if let record { record.store.confirm(id: record.id) }
            return
        }

        // Fetched the manifest but read nothing: the prompt was shown and not
        // confirmed, or confirmed too late. The row stays, unconfirmed - iOS
        // may yet have taken it, and this app cannot see the home screen.
        job?.set(fraction: 1, detail: "The install prompt was not confirmed in time.")
    }

    /// Takes back a row written for an install that never began. A row the
    /// attempt created is deleted; one it overwrote - an update or re-sign of an
    /// app already on the device - gets its previous values back, because the
    /// app is still installed and deleting the row would hide it.
    private static func undoRecord(_ record: (store: InstalledStore, id: UUID, previous: InstalledApp?)) {
        guard let previous = record.previous else {
            record.store.withdraw(id: record.id)
            return
        }
        record.store.record(bundleIdentifier: previous.bundleIdentifier,
                            displayName: previous.displayName,
                            version: previous.version,
                            sourceName: previous.sourceName,
                            certificateID: previous.certificateID,
                            libraryItemID: previous.libraryItemID)
        if previous.isConfirmed { record.store.confirm(id: record.id) }
    }

    /// Appends what this device can and cannot reach of itself, so a failed
    /// install says why without a trip to a screen that may be out of reach.
    private static func logLoopbackCheck(to job: InstallJob?) {
        Task.detached {
            let steps = await LoopbackProbe.run(hostname: LocalCA.hostname)
            await MainActor.run {
                job?.log("Loopback check:")
                for step in steps {
                    job?.log("  \(step.passed ? "ok" : "FAILED") - \(step.title): \(step.detail)")
                }
            }
        }
    }

    /// Lines for the job log describing every connection the server saw.
    static func connectionEvidence(_ delivery: LocalHTTPSServer.Delivery) -> [String] {
        guard delivery.connectionsAccepted > 0 else {
            return ["No connection reached the local server: iOS never opened one."]
        }
        var lines = ["\(delivery.connectionsAccepted) connection(s) reached the local server"
                   + (delivery.peers.isEmpty ? "" : " from \(delivery.peers.joined(separator: ", "))")
                   + "; \(delivery.handshakesCompleted) completed the TLS handshake."]
        if delivery.handshakesCompleted == 0 {
            lines.append("iOS connected but ended the handshake - it did not accept the certificate.")
        }
        for failure in delivery.connectionFailures { lines.append("Connection ended: \(failure)") }
        return lines
    }

    func stopServing() {
        InstallSafari.dismiss()
        graceTimer?.cancel()
        graceTimer = nil
        graceDeadline = nil
        servingJobID = nil
        server.stop()
        isServing = false
        endBackgroundAssertion()
    }

    /// Removes a file no Library record points at, once the installer is done
    /// reading it.
    private func scheduleFileCleanup(_ url: URL) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.serverGraceSeconds + 5) * 1_000_000_000)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func scheduleSignedCleanup(_ item: LibraryItem, in library: LibraryStore) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.serverGraceSeconds + 5) * 1_000_000_000)
            library.delete(item)
        }
    }

    // MARK: Background assertion

    private func beginBackgroundAssertion() {
        endBackgroundAssertion()
        // Silent audio first, while the app is still in front: it is what keeps
        // the server answering past the background task's thirty seconds. See
        // `InstallKeepAlive`.
        InstallKeepAlive.shared.start()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RubidiumInstall") {
            [weak self] in
            // The system is reclaiming us; shut down cleanly rather than being
            // killed mid-transfer.
            Task { @MainActor in self?.stopServing() }
        }
    }

    private func endBackgroundAssertion() {
        InstallKeepAlive.shared.stop()
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
