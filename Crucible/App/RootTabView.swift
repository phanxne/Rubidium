//
//  RootTabView.swift
//  Crucible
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

struct RootTabView: View {

    @EnvironmentObject private var radioactive: RadioactiveStore
    @EnvironmentObject private var sideloadStats: SideloadStatsStore
    @EnvironmentObject private var achievements: SideloadAchievementStore
    @EnvironmentObject private var onboarding: UncomfortableOnboardingStore

    /// Mirrors the store's published value into local state.
    ///
    /// Binding the cover straight to `$achievements.newlyUnlocked` builds a
    /// dependency cycle here - this same view also writes that property from
    /// `onReceive` - and SwiftUI resolves it by simply never presenting
    /// (AttributeGraph logs the cycle and moves on). Reading it into @State
    /// makes the write and the read two separate passes.
    @State private var celebrating: SideloadAchievement?

    /// Whether the uncomfortable questionnaire is standing in front of the app.
    @State private var interrogating = false

    var body: some View {
        tabs
            // Evaluated here rather than on the achievements screen: progress
            // moves while signing, which happens on another tab, and an unlock
            // nobody is looking at is not an unlock.
            .onReceive(sideloadStats.$stats) { stats in
                guard radioactive.isOn(.achievements) else { return }
                achievements.evaluate(
                    SideloadAchievementEngine.evaluate(
                        stats: stats, armedRadioactive: radioactive.activeCount))
            }
            // Armed and unanswered: the questionnaire stands in front of the
            // app, which is the whole idea. Answering it or leaving it both
            // end it.
            //
            // Driven from local state for the same reason the celebration is:
            // a cover bound to a derived Binding over these stores does not
            // present. The published values are read from the events rather
            // than the objects, because @Published fires on willSet and the
            // property still holds the old value at that point.
            .onAppear { interrogating = shouldInterrogate }
            .onReceive(radioactive.$enabled) { armed in
                interrogating = armed.contains(.uncomfortableOnboarding)
                             && !onboarding.completed
            }
            .onReceive(onboarding.$completed) { done in
                interrogating = radioactive.isOn(.uncomfortableOnboarding) && !done
            }
            .fullScreenCover(isPresented: $interrogating) {
                UncomfortableOnboardingFlow { interrogating = false }
            }
            .onReceive(achievements.$newlyUnlocked) { celebrating = $0 }
            .fullScreenCover(item: $celebrating) { achievement in
                AchievementCelebration(achievement: achievement) {
                    achievements.clearCelebration()
                }
            }
    }

    private var shouldInterrogate: Bool {
        radioactive.isOn(.uncomfortableOnboarding) && !onboarding.completed
    }

    private var tabs: some View {
        TabView {
            // Discovery leads: repositories are plumbing, and asking "which
            // repo?" before "which app?" is a question the user has no way to
            // answer yet. Browse follows it with the same catalogue organised
            // systematically rather than editorially; the repository index
            // itself sits one row inside Browse, which is as much prominence
            // as plumbing earns.
            DiscoverTab()
                .tabItem { Image(systemName: "square.grid.2x2.fill") }

            BrowseTab()
                .tabItem { Image(systemName: "square.stack.3d.up.fill") }

            LibraryTab()
                .tabItem { Image(systemName: "books.vertical") }

            InstalledTab()
                .tabItem { Image(systemName: DeviceChassis.current.symbolName) }

            SettingsTab()
                .tabItem { Image(systemName: "gearshape") }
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
