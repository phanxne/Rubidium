//
//  RubidiumApp.swift
//  Rubidium
//

import SwiftUI
import UIKit

/// Exists for two callbacks SwiftUI has no equivalent of.
final class AppDelegate: NSObject, UIApplicationDelegate {

    /// When a background download finishes while Rubidium is not running, iOS
    /// relaunches the app just long enough to deal with it and hands over a
    /// completion handler that must be called once every delegate callback has
    /// been delivered. An app that never calls it back gets killed.
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundDownloadSession.shared.setSystemCompletionHandler(completionHandler)
    }

    /// Background task handlers have to be registered before launching
    /// finishes, or iOS has nowhere to deliver a task it has already decided
    /// to run. There is no SwiftUI hook early enough.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
                     = nil) -> Bool {
        BackgroundStager.shared.register()
        return true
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
    @StateObject private var deviceApps = DeviceAppsStore()
    @StateObject private var tweaks = TweakStore()
    @StateObject private var tweakCatalog = TweakCatalogStore()
    @StateObject private var appCategories = AppCategoryStore()
    @StateObject private var signingOptions = SigningOptionsStore()
    @StateObject private var filters = FilterStore()
    @StateObject private var installChoices = InstallChoiceStore()
    // Takes its dependencies per call rather than at init, so no ordering
    // relationship exists between these stores.
    @StateObject private var installer = InstallCoordinator()
    @StateObject private var installQueue = InstallQueue()
    @StateObject private var expiry = ExpiryNotifier()

    init() {
        // Start reading the saved Discover feed now, before the first view
        // exists, so it is ready by the time the tab asks for it.
        DiscoverTab.preloadSavedFeed()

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
                .environmentObject(deviceApps)
                .environmentObject(installer)
                .environmentObject(installQueue)
                .environmentObject(tweaks)
                .environmentObject(tweakCatalog)
                .environmentObject(appCategories)
                .environmentObject(signingOptions)
                .environmentObject(filters)
                .environmentObject(installChoices)
                .environmentObject(expiry)
                .environment(\.managedObjectContext, CoreDataStack.shared.viewContext)
                .accented(by: theme)
                // The metadata store is not a view and cannot observe a
                // preference itself; this is the one place that knows about
                // both. Applied on arrival as well as on change, so a launch
                // with the setting already off never fires a lookup.
                .onAppear {
                    // The live stores, so a staging run that happens while the
                    // app is in memory writes through the same Library the UI
                    // is reading rather than a second copy of it.
                    BackgroundStager.shared.useStores {
                        StagingStores(certificates: certificates,
                                      library: library,
                                      installed: installed,
                                      tweaks: tweaks,
                                      options: signingOptions,
                                      installer: installer,
                                      tls: tls)
                    }
                    BackgroundStager.shared.scheduleIfNeeded()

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
                // What there is to stage changes with both of these: a fresh
                // certificate is what makes a re-sign possible at all, and an
                // install is what makes one necessary.
                .onReceive(certificates.$certificates) { _ in
                    BackgroundStager.shared.scheduleIfNeeded()
                }
                .onReceive(installed.$apps) { _ in
                    BackgroundStager.shared.scheduleIfNeeded()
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
                #if targetEnvironment(simulator)
                .task {
                    // Simulator only - these builds never ship.
                    // `-RubidiumImportSigned <path to IPA>`: adds an IPA that is
                    // already signed to the Library as a signed copy, so the
                    // simulator install path can be exercised without a
                    // signing certificate in the simulator.
                    let arguments = ProcessInfo.processInfo.arguments
                    // `-RubidiumImportIdentity <key or PEM> <profile>`: imports
                    // a signing identity once, so signing can run in the
                    // simulator without driving the file pickers.
                    if let flag = arguments.firstIndex(of: "-RubidiumImportIdentity"),
                       arguments.indices.contains(flag + 2) {
                        let profileURL = URL(fileURLWithPath: arguments[flag + 2])
                        let name = (try? ProvisioningProfile.parse(data: Data(contentsOf: profileURL)))?.name
                        if !certificates.certificates.contains(where: { $0.name == name }) {
                            do {
                                try certificates.importIdentity(
                                    identityURL: URL(fileURLWithPath: arguments[flag + 1]),
                                    password: "",
                                    profileURL: profileURL)
                                print("-RubidiumImportIdentity: imported \(name ?? "identity")")
                            } catch {
                                print("-RubidiumImportIdentity failed: \(error)")
                            }
                        }
                    }
                    if let flag = arguments.firstIndex(of: "-RubidiumImportSigned"),
                       arguments.indices.contains(flag + 1) {
                        let source = URL(fileURLWithPath: arguments[flag + 1])
                        let copy = Paths.signed.appendingPathComponent(source.lastPathComponent)
                        try? FileManager.default.removeItem(at: copy)
                        try? FileManager.default.copyItem(at: source, to: copy)
                        let metadata = try? IPAMetadataReader.read(ipa: copy)
                        _ = try? library.registerSigned(fileURL: copy,
                                                        displayName: metadata?.displayName ?? source.lastPathComponent,
                                                        bundleIdentifier: metadata?.bundleIdentifier,
                                                        version: metadata?.version,
                                                        originalItemID: nil,
                                                        certificateID: nil,
                                                        sourceName: "Simulator test")
                    }
                }
                #endif
        }
    }
}
