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
///   - a deep cutout inset      -> Dynamic Island
///   - anything else            -> a notch
///
/// The window must only be read outside a view body. Reading a window's
/// `safeAreaInsets` while SwiftUI is computing a body makes UIKit lay the
/// window out in the middle of that update, and after that no navigation
/// link inside a sheet pushes its screen: every NavigationStack push from a
/// sheet silently does nothing for the rest of the session. RootTabView
/// therefore keeps the chassis in state and resolves it once it has appeared.
///
/// It must not be a plain `static let` either: that is a global initialised
/// through dispatch_once, and reaching UIApplication from inside it during
/// the first view body deadlocks on the once token (EXC_BREAKPOINT in
/// _dispatch_once_wait).
enum DeviceChassis: Equatable {
    case homeButton
    case notch
    case dynamicIsland

    var symbolName: String {
        switch self {
        case .homeButton:    return CompatibleSymbol.name("iphone.gen1")
        case .notch:         return CompatibleSymbol.name("iphone.gen2")
        case .dynamicIsland: return CompatibleSymbol.name("iphone.gen3")
        }
    }

    /// Classifies a front from a full-screen window's safe-area insets, in
    /// either orientation.
    static func classify(_ insets: UIEdgeInsets) -> DeviceChassis {
        // Every notch/island device has a home indicator, which leaves a
        // bottom inset in portrait and landscape alike; no home-button device
        // has one. That single bit separates gen1 from the rest.
        guard insets.bottom > 0 else { return .homeButton }

        // The cutout sits on the top edge in portrait and on a side in
        // landscape. Notched devices inset it by 44-48pt; every Dynamic
        // Island device by 59pt or more. 51 splits them with room on both
        // sides.
        let cutout = max(insets.top, insets.left, insets.right)
        return cutout >= 51 ? .dynamicIsland : .notch
    }

    /// Reads the app's window. Never call this from a view body; see above.
    @MainActor static func detect() -> DeviceChassis? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        return classify(window.safeAreaInsets)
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
    /// Resolved once the window exists; see `DeviceChassis`.
    @State private var chassis = DeviceChassis.notch

    var body: some View {
        tabView
            .environmentObject(router)
            .sheet(isPresented: $showingGetStarted) { GetStartedSheet() }
            .onAppear {
                if let detected = DeviceChassis.detect() { chassis = detected }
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
                Tab("Discover", systemImage: CompatibleSymbol.name("text.rectangle.page"), value: AppTab.discover) { DiscoverTab() }
                Tab("Library", systemImage: "square.grid.2x2.fill", value: AppTab.library) { LibraryTab() }
                Tab("Installed", systemImage: chassis.symbolName,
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
                    .tabItem { Label("Sources", systemImage: CompatibleSymbol.name("globe.desk")) }
                    .tag(AppTab.discover)
            } else {
                DiscoverTab()
                    .tabItem { Label("Discover", systemImage: CompatibleSymbol.name("text.rectangle.page")) }
                    .tag(AppTab.discover)
            }

            LibraryTab()
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                .tag(AppTab.library)

            InstalledTab()
                .tabItem { Label("Installed", systemImage: chassis.symbolName) }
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
    @Environment(\.dynamicTypeSize) private var typeSize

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
                            // The banner stays pinned above the content, so
                            // at the accessibility sizes its lines are capped
                            // rather than letting it take half the screen.
                            // VoiceOver still reads the whole text, and the
                            // screen it opens spells everything out.
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(typeSize.isAccessibilitySize ? 1 : nil)
                                Text(message(for: certificate))
                                    .font(.caption)
                                    .lineLimit(typeSize.isAccessibilitySize ? 2 : nil)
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
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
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
