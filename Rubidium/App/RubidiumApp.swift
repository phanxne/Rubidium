//
//  RubidiumApp.swift
//  Rubidium
//

import SwiftUI
import UIKit

@main
struct RubidiumApp: App {

    @StateObject private var theme = ThemeManager()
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
    // Takes its dependencies per call rather than at init, so no ordering
    // relationship exists between these stores.
    @StateObject private var installer = InstallCoordinator()
    @StateObject private var radioactive = RadioactiveStore()
    @StateObject private var sideloadStats = SideloadStatsStore.shared
    @StateObject private var achievements = SideloadAchievementStore()
    @StateObject private var market = CertificateMarketStore()
    @StateObject private var onboarding = UncomfortableOnboardingStore()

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
                .environmentObject(radioactive)
                .environmentObject(sideloadStats)
                .environmentObject(achievements)
                .environmentObject(market)
                .environmentObject(onboarding)
                .environmentObject(certificates)
                .environmentObject(library)
                .environmentObject(sources)
                .environmentObject(downloader)
                .environmentObject(tls)
                .environmentObject(installed)
                .environmentObject(installer)
                .environmentObject(tweaks)
                .environmentObject(tweakCatalog)
                .environmentObject(appCategories)
                .environmentObject(signingOptions)
                .environment(\.managedObjectContext, CoreDataStack.shared.viewContext)
                .accented(by: theme)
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
