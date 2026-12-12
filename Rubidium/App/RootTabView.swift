//
//  RootTabView.swift
//  Rubidium
//

import SwiftUI
import UIKit

// MARK: - Device chassis

/// Which iPhone front the app is running on, so the Installed tab can show a
/// phone that looks like the one in the user's hand.
///
/// There is no API for "does this device have a Dynamic Island", so it is read
/// off the safe area, which is the thing the cutout actually changes:
///
///   - no bottom inset          -> a home button
///   - a tall top inset         -> Dynamic Island
///   - anything else with a top -> a notch
///
/// Resolved once and cached on the main actor. It must NOT be a plain
/// `static let`: that is a global initialised through dispatch_once, and
/// reaching UIApplication from inside it during the first view body deadlocks
/// on the once token (EXC_BREAKPOINT in _dispatch_once_wait). A main-actor
/// cache gets the same read-once behaviour without a global initialiser.
enum DeviceChassis {
    case homeButton
    case notch
    case dynamicIsland

    var symbolName: String {
        switch self {
        case .homeButton:    return "iphone.gen1"
        case .notch:         return "iphone.gen2"
        case .dynamicIsland: return "iphone.gen3"
        }
    }

    @MainActor private static var cached: DeviceChassis?

    @MainActor static var current: DeviceChassis {
        if let cached { return cached }
        let resolved = detect()
        cached = resolved
        return resolved
    }

    @MainActor private static func detect() -> DeviceChassis {
        let insets = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets

        guard let insets else { return .notch }

        // Every notch/island device has a home indicator; no home-button device
        // has one. That single bit separates gen1 from the rest.
        guard insets.bottom > 0 else { return .homeButton }

        // Notched devices sit at 44-48pt of top inset; every Dynamic Island
        // device is 59pt or more. 51 splits them with room on both sides.
        return insets.top >= 51 ? .dynamicIsland : .notch
    }
}

/// The tabs, so a screen can send someone to another one.
enum AppTab: Hashable {
    /// Discover, or Sources in Dumb Mode: whichever tab finds apps.
    case discover
    case library
    case installed
    case settings
    case search
}

@MainActor
final class TabRouter: ObservableObject {
    @Published var selected: AppTab = .discover
}

struct RootTabView: View {

    @EnvironmentObject private var preferences: Preferences
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var tls: TLSIdentityStore

    @StateObject private var router = TabRouter()
    @AppStorage(GetStarted.seenKey) private var hasSeenGetStarted = false
    @State private var showingGetStarted = false

    var body: some View {
        tabView
            .environmentObject(router)
            .sheet(isPresented: $showingGetStarted) { GetStartedSheet() }
            .onAppear {
                let state = SetupState(sources: sources, certificates: certificates, tls: tls,
                                       method: InstallMethod.current,
                                       endpoint: InstallMethod.manifestEndpoint?.absoluteString)
                guard GetStarted.showsOnLaunch(hasSeen: hasSeenGetStarted, state: state) else { return }
                // Seen as soon as it appears: skipping it, or swiping it away,
                // means it does not come back on its own. Settings keeps it.
                hasSeenGetStarted = true
                showingGetStarted = true
            }
    }

    @ViewBuilder private var tabView: some View {
        if #available(iOS 26.0, *), !preferences.isDumbMode {
            // The App Store's arrangement: search is a tab of its own, at the
            // trailing end of the bar.
            TabView(selection: $router.selected) {
                Tab("Discover", systemImage: "text.rectangle.page", value: AppTab.discover) { DiscoverTab() }
                Tab("Library", systemImage: "square.grid.2x2.fill", value: AppTab.library) { LibraryTab() }
                Tab("Installed", systemImage: DeviceChassis.current.symbolName,
                    value: AppTab.installed) { InstalledTab() }
                Tab("Settings", systemImage: "gearshape", value: AppTab.settings) { SettingsTab() }
                Tab(value: AppTab.search, role: .search) { DiscoverSearchView() }
            }
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $router.selected) {
            // One tab for finding an app, not two. Browse used to sit beside
            // this one with the same catalogue arranged systematically, which
            // in practice meant a second search field and a second set of
            // lists over the same rows. Discover carries the search now, and
            // repositories - which are plumbing - live behind a button in its
            // navigation bar rather than a fifth of the tab bar.
            //
            // Dumb Mode swaps that first tab outright. Discover is the
            // arranging - it exists to turn a pile of listings into a feed -
            // so a mode whose whole point is that nothing is arranged has
            // nothing to show there.
            if preferences.isDumbMode {
                SourcesTab()
                    .tabItem { Label("Sources", systemImage: "globe.desk") }
                    .tag(AppTab.discover)
            } else {
                DiscoverTab()
                    .tabItem { Label("Discover", systemImage: "text.rectangle.page") }
                    .tag(AppTab.discover)
            }

            LibraryTab()
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                .tag(AppTab.library)

            InstalledTab()
                .tabItem { Label("Installed", systemImage: DeviceChassis.current.symbolName) }
                .tag(AppTab.installed)

            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}

// MARK: - Expiry banner

/// Shown at the top of a tab when any stored certificate is expired or close to it.
struct CertificateExpiryBanner: View {

    @EnvironmentObject private var certificates: CertificateStore

    var body: some View {
        let attention = certificates.certificatesNeedingAttention
        if !attention.isEmpty {
            VStack(spacing: 0) {
                ForEach(attention) { certificate in
                    NavigationLink {
                        CertificateDetailView(certificate: certificate)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: certificate.status.isCritical
                                  ? "exclamationmark.octagon.fill"
                                  : "exclamationmark.triangle.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(message(for: certificate))
                                    .font(.caption)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .opacity(0.5)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .foregroundStyle(certificate.status.isCritical ? .red : .orange)
                        .background((certificate.status.isCritical ? Color.red : Color.orange)
                            .opacity(0.12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func message(for certificate: StoredCertificate) -> String {
        switch certificate.status {
        case .expired:
            return "Expired. Apps signed with it will stop launching."
        case .expiringSoon(let days):
            return days == 0
                ? "Expires today. Re-sign your apps before it does."
                : "Expires in \(days) day\(days == 1 ? "" : "s"). Re-sign your apps."
        case .valid, .unknown:
            return ""
        }
    }
}
