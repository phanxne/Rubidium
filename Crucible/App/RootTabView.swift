//
//  RootTabView.swift
//  Crucible
//

import SwiftUI

struct RootTabView: View {

    var body: some View {
        TabView {
            SourcesTab()
                .tabItem { Label("Sources", systemImage: "square.stack.3d.up") }

            LibraryTab()
                .tabItem { Label("Library", systemImage: "shippingbox") }

            InstalledTab()
                .tabItem { Label("Installed", systemImage: "iphone") }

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
