//
//  BackgroundStager.swift
//  Rubidium
//
//  Signs the apps a certificate rollover is about to need, while nobody is
//  asking for it.
//
//  The re-sign itself is the slow half of Refresh Day and the half that needs
//  nobody: reading an original, signing it, writing a signed copy. Only the
//  install prompt needs a person. So the ideal is that by the time the user
//  opens Rubidium after importing a fresh certificate, everything is already
//  signed and all that is left is tapping through the prompts.
//
//  Two constraints shape what this can actually do.
//
//  1. The signing key is stored `WhenUnlockedThisDeviceOnly` - see
//     `KeychainStore`. That is a deliberate trade, and it means this cannot
//     read the key while the device is locked. A task that fires against a
//     locked phone reschedules itself rather than failing; in practice it runs
//     during an idle moment while the phone is in the user's hand. Making this
//     work overnight would mean weakening the key to `AfterFirstUnlock`, which
//     is a decision about the user's certificate, not a detail of scheduling.
//
//  2. It signs, and does not download. An app whose original is gone needs a
//     trip back to its repository, which can find a different build than the
//     one installed - something the queue tells the user about and this cannot.
//     Those are left for the foreground. `Keep Originals for Re-signing` is
//     what makes this the common case rather than the rare one.
//

import BackgroundTasks
import Foundation
import UIKit
import UserNotifications

/// The stores a staging run needs.
///
/// Handed in rather than built here whenever a scene exists, because a second
/// `LibraryStore` reading the same Core Data store would write rows the one on
/// screen never hears about. A background launch has no scene and no such
/// conflict, so there it builds its own.
@MainActor
struct StagingStores {
    let certificates: CertificateStore
    let library: LibraryStore
    let installed: InstalledStore
    let tweaks: TweakStore
    let options: SigningOptionsStore
    let installer: InstallCoordinator
    let tls: TLSIdentityStore

    var installContext: InstallContext {
        InstallContext(tls: tls,
                       certificates: certificates,
                       library: library,
                       installed: installed,
                       tweaks: tweaks)
    }

    static func standalone() -> StagingStores {
        StagingStores(certificates: CertificateStore(),
                      library: LibraryStore(),
                      installed: InstalledStore(),
                      tweaks: TweakStore(),
                      options: SigningOptionsStore(),
                      installer: InstallCoordinator(),
                      tls: TLSIdentityStore())
    }
}

@MainActor
final class BackgroundStager {

    static let shared = BackgroundStager()

    /// Also listed under `BGTaskSchedulerPermittedIdentifiers` in Info.plist;
    /// registering an identifier that is not there is a hard failure.
    static let identifier = "com.rubidium.stage"

    private static let notificationIdentifier = "staged.ready"

    /// How long to wait before asking for the first run, and before asking
    /// again after one that could do nothing.
    private static let firstDelay: TimeInterval = 15 * 60
    private static let retryDelay: TimeInterval = 2 * 3600

    /// Set by the app when a scene exists. See `StagingStores`.
    private var liveStores: (@MainActor () -> StagingStores)?

    /// Whether the user has left this on. Read from the same defaults key
    /// `Preferences` writes, because a background launch has no `Preferences`
    /// instance and no scene to build one in.
    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "prefs.backgroundStaging") as? Bool ?? true
    }

    private init() {}

    func useStores(_ provider: @escaping @MainActor () -> StagingStores) {
        liveStores = provider
    }

    // MARK: Scheduling

    /// Registers the handler. Must happen before the app finishes launching,
    /// or iOS has nowhere to deliver a task it already decided to run.
    nonisolated func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier,
                                        using: nil) { task in
            guard let task = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in BackgroundStager.shared.run(task) }
        }
    }

    /// Asks for a run, if there is anything a run could do.
    ///
    /// Cheap to call often - submitting replaces any pending request for the
    /// same identifier - so it is called whenever the shape of the work could
    /// have changed: a certificate imported, an app installed, a launch.
    func scheduleIfNeeded(after delay: TimeInterval? = nil) {
        guard isEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            return
        }

        let stores = liveStores?() ?? StagingStores.standalone()
        guard !Self.work(in: stores).apps.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            return
        }

        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        // Nothing here touches the network - see the note at the top - and
        // requiring power would push every run into the hours when the device
        // is locked and the signing key is unreadable.
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(delay ?? Self.firstDelay)

        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: What there is to do

    /// The apps a run would sign, and the certificate it would sign them with.
    ///
    /// Only apps on a certificate that has expired or is close to it, only
    /// while a healthy certificate exists to replace it, and only where the
    /// original is still on disk. An app whose original is gone belongs in the
    /// foreground queue, where the user can be told that re-downloading it may
    /// find a different build.
    static func work(in stores: StagingStores) -> (certificate: StoredCertificate?,
                                                   apps: [InstalledApp]) {

        let certificates = stores.certificates.certificates
        let healthy = certificates.first { $0.isDefault && !$0.status.isCritical && !$0.status.isWarning }
            ?? certificates.first { !$0.status.isCritical && !$0.status.isWarning }

        guard let healthy else { return (nil, []) }

        let apps = stores.installed.appsNeedingResign(certificates: certificates)
            .filter { $0.certificateID != healthy.id }
            .filter { app in
                guard let id = app.libraryItemID,
                      let item = stores.library.item(id: id) else { return false }
                return item.fileExists
            }

        return (healthy, apps)
    }

    // MARK: Running

    private func run(_ task: BGProcessingTask) {
        let work = Task { @MainActor in
            let signed = await stageAll()
            // Whatever is left - a locked device, an app whose original went
            // missing - is worth another go later rather than waiting for the
            // next launch to notice.
            scheduleIfNeeded(after: Self.retryDelay)
            if signed > 0 { await notify(count: signed) }
            task.setTaskCompleted(success: true)
        }

        task.expirationHandler = { work.cancel() }
    }

    /// Signs everything it can, and returns how many it got through.
    @discardableResult
    func stageAll() async -> Int {
        guard isEnabled else { return 0 }

        // The keychain gate. `WhenUnlocked` items are unreadable while the
        // device is locked, and a signature that fails for that reason would
        // otherwise look like a broken certificate.
        guard UIApplication.shared.isProtectedDataAvailable else { return 0 }

        let stores = liveStores?() ?? StagingStores.standalone()
        let (certificate, apps) = Self.work(in: stores)
        guard let certificate, !apps.isEmpty else { return 0 }

        var signed = 0
        for app in apps {
            guard !Task.isCancelled else { break }
            guard let itemID = app.libraryItemID,
                  let item = stores.library.item(id: itemID), item.fileExists else { continue }

            var options = stores.options.options(forBundleIdentifier: app.bundleIdentifier)
            // Same reason as the queue: iOS decides "update" against "second
            // copy" on the bundle identifier alone.
            options.bundleIdentifier = app.bundleIdentifier
            options.randomizeBundleIdentifier = false

            // Already signed with this certificate and these options by an earlier
            // run: the original is kept and the installed row keeps its old
            // certificate until the user installs, so without this every run
            // would sign the same apps again.
            if let existing = stores.library.reusableSignature(
                    of: item.id,
                    certificateID: certificate.id,
                    optionsChangedAt: stores.options.lastChanged),
               existing.bundleIdentifier == app.bundleIdentifier {
                continue
            }

            let result = await stores.installer.sign(item: item,
                                                     certificate: certificate,
                                                     options: options,
                                                     sourceName: app.sourceName,
                                                     context: stores.installContext)
            if case .success = result { signed += 1 }
        }

        return signed
    }

    // MARK: Telling the user

    private func notify(count: Int) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }

        let content = UNMutableNotificationContent()
        let apps = count == 1 ? "1 app" : "\(count) apps"
        content.title = "\(apps) re-signed and ready"
        content.body = "Open Rubidium to install \(count == 1 ? "it" : "them"). Each one needs "
                     + "a tap to confirm."
        content.sound = .default

        // Fires as soon as iOS will take it. A trigger of nil delivers
        // immediately, which is what this is - the work is already done.
        try? await center.add(UNNotificationRequest(identifier: Self.notificationIdentifier,
                                                    content: content,
                                                    trigger: nil))
    }
}
