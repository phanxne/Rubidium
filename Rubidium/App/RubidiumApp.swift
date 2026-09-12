//
//  RubidiumApp.swift
//  Rubidium
//

import SwiftUI
import UIKit

/// Exists for one callback.
///
/// When a background download finishes while Rubidium is not running, iOS
/// relaunches the app just long enough to deal with it and hands over a
/// completion handler that must be called once every delegate callback has
/// been delivered. There is no SwiftUI equivalent, and an app that never calls
/// it back gets killed.
final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundDownloadSession.shared.setSystemCompletionHandler(completionHandler)
    }
}

@main
struct RubidiumApp: App {

    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var theme = ThemeManager()
    @StateObject private var preferences = Preferences()
    @StateObject private var certificates = CertificateStore()
    @StateObject private var library = LibraryStore()
    @StateObject private var sources = SourceStore()
    @StateObject private var downloader = AppDownloader()
    @StateObject private var tls = TLSIdentityStore()
    @StateObject private var installed = InstalledStore()
    @StateObject private var tweaks = TweakStore()
    @StateObject private var tweakCatalog = TweakCatalogStore()
    @StateObject private var appCategories = AppCategoryStore()
    @StateObject private var signingOptions = SigningOptionsStore()
    @StateObject private var installChoices = InstallChoiceStore()
    // Takes its dependencies per call rather than at init, so no ordering
    // relationship exists between these stores.
    @StateObject private var installer = InstallCoordinator()
    @StateObject private var installQueue = InstallQueue()
    @StateObject private var expiry = ExpiryNotifier()

    init() {
        // A sign that was killed mid-run leaves an extracted IPA behind, which
        // can be gigabytes. Clear those before doing anything else.
        Paths.purgeStaleScratchDirectories()

        // SwiftUI has no modifier for the selected segment's title colour, and
        // the system default is the label colour, which reads as low contrast
        // against a tinted selection. UISegmentedControl's appearance proxy is
        // the only way to reach it.
        UISegmentedControl.appearance().setTitleTextAttributes(
            [.foregroundColor: UIColor.white], for: .selected)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(theme)
                .environmentObject(preferences)
                .environmentObject(certificates)
                .environmentObject(library)
                .environmentObject(sources)
                .environmentObject(downloader)
                .environmentObject(tls)
                .environmentObject(installed)
                .environmentObject(installer)
                .environmentObject(installQueue)
                .environmentObject(tweaks)
                .environmentObject(tweakCatalog)
                .environmentObject(appCategories)
                .environmentObject(signingOptions)
                .environmentObject(installChoices)
                .environmentObject(expiry)
                .environment(\.managedObjectContext, CoreDataStack.shared.viewContext)
                .accented(by: theme)
                // The metadata store is not a view and cannot observe a
                // preference itself; this is the one place that knows about
                // both. Applied on arrival as well as on change, so a launch
                // with the setting already off never fires a lookup.
                .onAppear {
                    appCategories.usesAppStoreInfo = !preferences.disablesAppStoreInfo
                    library.unifiesInstalls = preferences.usesUnifiedInstall
                    library.keepsOriginals = preferences.keepsOriginals
                }
                .onReceive(preferences.$disablesAppStoreInfo) { disabled in
                    appCategories.usesAppStoreInfo = !disabled
                }
                .onReceive(preferences.$usesUnifiedInstall) { unified in
                    library.unifiesInstalls = unified
                }
                .onReceive(preferences.$keepsOriginals) { keeps in
                    library.keepsOriginals = keeps
                }
                // Reminders are rebuilt whenever either half of "which apps
                // depend on which certificate" moves. Neither store can do this
                // itself: the notifier needs both at once.
                .onReceive(certificates.$certificates) { certs in
                    Task { await expiry.reschedule(certificates: certs, apps: installed.apps) }
                }
                .onReceive(installed.$apps) { apps in
                    Task {
                        await expiry.reschedule(certificates: certificates.certificates,
                                                apps: apps)
                    }
                }
                .task {
                    // Before anything else: until the session object exists,
                    // iOS has nowhere to deliver the results of downloads that
                    // finished while the app was not running.
                    downloader.attach(library: library)
                }
                .task {
                    // Honours the TTL, so this is a no-op on a warm launch.
                    await sources.refreshAll()
                }
                .task {
                    await tweakCatalog.refreshIfStale()
                }
        }
    }
}
