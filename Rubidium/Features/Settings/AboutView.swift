//
//  AboutView.swift
//  Rubidium
//

import SwiftUI

struct AboutView: View {

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    Text(Config.appName)
                        .font(.title2.weight(.semibold))
                    Text(Config.versionString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }

            Section {
                Text("An on-device signer and installer. Import your own Apple Developer "
                   + "certificate, re-sign apps from AltStore-format repositories, and install "
                   + "them without a Mac.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Open source") {
                creditRow(name: Config.Credits.zsign.name,
                          detail: "Signing engine · \(Config.Credits.zsign.license)",
                          url: Config.Credits.zsign.url)
                creditRow(name: Config.Credits.openSSL.name,
                          detail: "Cryptography · \(Config.Credits.openSSL.license)",
                          url: Config.Credits.openSSL.url)
                creditRow(name: Config.Credits.inspiration.name,
                          detail: Config.Credits.inspiration.note,
                          url: Config.Credits.inspiration.url)
                NavigationLink("Licences") {
                    LicencesView()
                }
            }

            Section {
                Link(destination: Config.repositoryURL) {
                    HStack {
                        Label("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                }
                .tint(.primary)
            } footer: {
                Text("Rubidium is sideloaded, not distributed through the App Store. "
                   + "It cannot install itself for the first time - use Xcode or an "
                   + "existing sideloader for the initial install.")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func creditRow(name: String, detail: String, url: URL) -> some View {
        Link(destination: url) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    // Inside a Link, .primary and .secondary resolve against
                    // the tint, so the plain colours are named outright.
                    Text(name).foregroundStyle(Color.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
