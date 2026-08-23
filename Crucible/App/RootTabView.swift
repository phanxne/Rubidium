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
/// Read once at launch. The insets are stable for the life of the process, and
/// looking them up per render would mean touching UIWindow from a view body.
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

    static let current: DeviceChassis = detect()

    private static func detect() -> DeviceChassis {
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

    var body: some View {
        TabView {
            SourcesTab()
                .tabItem { Label("Sources", systemImage: "square.stack.3d.up") }

            LibraryTab()
                .tabItem { Label("Library", systemImage: "books.vertical") }

            InstalledTab()
                .tabItem { Label("Installed", systemImage: DeviceChassis.current.symbolName) }

            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gearshape") }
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
