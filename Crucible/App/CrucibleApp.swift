//
//  CrucibleApp.swift
//  Crucible
//

import SwiftUI

@main
struct CrucibleApp: App {

    @StateObject private var theme = ThemeManager()
    @StateObject private var certificates = CertificateStore()
    @StateObject private var library = LibraryStore()
    @StateObject private var sources = SourceStore()
    @StateObject private var downloader = AppDownloader()
    @StateObject private var tls = TLSIdentityStore()
    @StateObject private var installed = InstalledStore()
    @StateObject private var tweaks = TweakStore()
    @StateObject private var signingOptions = SigningOptionsStore()
    // Takes its dependencies per call rather than at init, so no ordering
    // relationship exists between these stores.
    @StateObject private var installer = InstallCoordinator()

    init() {
        // A sign that was killed mid-run leaves an extracted IPA behind, which
        // can be gigabytes. Clear those before doing anything else.
        Paths.purgeStaleScratchDirectories()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(theme)
                .environmentObject(certificates)
                .environmentObject(library)
                .environmentObject(sources)
                .environmentObject(downloader)
                .environmentObject(tls)
                .environmentObject(installed)
                .environmentObject(installer)
                .environmentObject(tweaks)
                .environmentObject(signingOptions)
                .environment(\.managedObjectContext, CoreDataStack.shared.viewContext)
                .accented(by: theme)
                .task {
                    // Honours the TTL, so this is a no-op on a warm launch.
                    await sources.refreshAll()
                }
        }
    }
}
