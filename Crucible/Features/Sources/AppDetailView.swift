//
//  AppDetailView.swift
//  Crucible
//

import SwiftUI

struct AppDetailView: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var certificates: CertificateStore

    @State private var selectedVersion: AltAppVersion?
    @State private var isDescriptionExpanded = false
    @State private var pendingSign: LibraryItem?
    @State private var errorMessage: String?

    private var app: AltApp { browseApp.app }

    private var version: AltAppVersion? {
        selectedVersion ?? app.latestCompatibleVersion
    }

    /// A matching unsigned original already in the Library, if any.
    ///
    /// Prefers an exact version match, but falls back to any build of the same
    /// app: the repository's declared version and the IPA's real
    /// CFBundleShortVersionString often disagree, and offering a redundant
    /// re-download because of that is worse than being slightly imprecise.
    private var existingDownload: LibraryItem? {
        let candidates = library.unsigned.filter { $0.bundleIdentifier == app.bundleIdentifier }
        return candidates.first { $0.version == version?.version } ?? candidates.first
    }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forBundleIdentifier: app.bundleIdentifier)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                actionArea

                if !app.screenshots.forCurrentDevice().isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Preview")
                        ScreenshotCarousel(screenshots: app.screenshots.forCurrentDevice())
                    }
                }

                if let description = app.localizedDescription, !description.isEmpty {
                    descriptionSection(description)
                }

                if let version { versionSection(version) }

                if !app.permissions.isEmpty { permissionsSection }

                informationSection
            }
            .padding(.vertical, 16)
        }
        // No .navigationTitle here - the header below already shows the name
        // at a larger size with the icon and developer, so an inline nav
        // title would just repeat it right above.
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pendingSign) { item in
            PrepareSignSheet(item: item)
        }
        .alert("Download failed",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            RemoteAppIconView(url: app.iconURL, size: 84)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)

                if let developer = app.developerName {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let subtitle = app.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if app.isPatreonGated {
                    Label("Patreon only", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    // MARK: Action

    @ViewBuilder private var actionArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let job = activeJob, job.state == .downloading {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: job.fraction)
                    HStack {
                        Text("Downloading…").font(.caption)
                        Spacer()
                        Text(job.progressDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel") { downloader.cancel(job) }
                        .font(.caption)
                }
            } else if let existing = existingDownload {
                HStack(spacing: 10) {
                    Button {
                        pendingSign = existing
                    } label: {
                        Label("Sign", systemImage: "signature")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(certificates.certificates.isEmpty)

                    Button {
                        download()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }

                if certificates.certificates.isEmpty {
                    Text("Import a certificate in Settings before signing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Already in your Library as an unsigned original.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    download()
                } label: {
                    Label(downloadLabel, systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(version == nil)

                if let version, !version.isCompatibleWithCurrentDevice {
                    Label(compatibilityMessage(version), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if app.isPatreonGated {
                    Text("This app is gated behind Patreon. Crucible does not sign in to Patreon, "
                       + "so the download will fail unless the link is public.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let job = activeJob, case .failed(let message) = job.state {
                Label(message, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16)
    }

    private var downloadLabel: String {
        guard let version, version.size > 0 else { return "Download" }
        return "Download · \(version.formattedSize)"
    }

    private func compatibilityMessage(_ version: AltAppVersion) -> String {
        if let minimum = version.minOSVersion {
            return "This build wants iOS \(minimum) or later. It will download, but may not run."
        }
        if let maximum = version.maxOSVersion {
            return "This build supports up to iOS \(maximum). It will download, but may not run."
        }
        return "This build is not marked compatible with your device."
    }

    // MARK: Sections

    private func descriptionSection(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Description")
            Text(description)
                .font(.subheadline)
                .lineLimit(isDescriptionExpanded ? nil : 6)
                .fixedSize(horizontal: false, vertical: true)

            if description.count > 280 {
                Button(isDescriptionExpanded ? "Show less" : "Show more") {
                    withAnimation { isDescriptionExpanded.toggle() }
                }
                .font(.caption.weight(.medium))
            }
        }
        .padding(.horizontal, 16)
    }

    private func versionSection(_ current: AltAppVersion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Version \(current.displayVersion)")
                Spacer()
                if let date = current.date {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Sloppier repos put the same text in both the app-level
            // description and every version's release notes - showing both
            // sections in that case just repeats the same paragraph twice.
            if let notes = current.localizedDescription, !notes.isEmpty,
               notes != app.localizedDescription {
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if app.versions.count > 1 {
                Menu {
                    ForEach(app.versions) { entry in
                        Button {
                            selectedVersion = entry
                        } label: {
                            Text(entry.isCompatibleWithCurrentDevice
                                 ? entry.displayVersion
                                 : "\(entry.displayVersion) (incompatible)")
                        }
                    }
                } label: {
                    Label("Choose another version (\(app.versions.count) available)",
                          systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.medium))
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Permissions")

            if !app.permissions.entitlements.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(app.permissions.entitlements, id: \.self) { entitlement in
                        Text(entitlement)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Entitlements the app declares. Crucible replaces these with your "
                   + "provisioning profile's entitlements when signing, so any the profile "
                   + "does not grant will stop working.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }

            if !app.permissions.privacy.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(app.permissions.privacy.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(key).font(.caption.weight(.medium))
                            if !value.isEmpty {
                                Text(value)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Information")
            VStack(spacing: 6) {
                DetailRow(label: "Bundle ID", value: app.bundleIdentifier, monospaced: true)
                if let category = app.category {
                    DetailRow(label: "Category", value: category.capitalized)
                }
                if let version, version.size > 0 {
                    DetailRow(label: "Size", value: version.formattedSize)
                }
                if let minimum = version?.minOSVersion {
                    DetailRow(label: "Requires", value: "iOS \(minimum)")
                }
                DetailRow(label: "Repository", value: browseApp.sourceName)
            }
            .font(.callout)
        }
        .padding(.horizontal, 16)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline)
    }

    // MARK: Actions

    private func download() {
        guard let version else { return }
        Task { @MainActor in
            let state = await downloader.download(app: app,
                                                  version: version,
                                                  sourceName: browseApp.sourceName,
                                                  into: library)
            if case .failed(let message) = state {
                errorMessage = message
            }
        }
    }
}
