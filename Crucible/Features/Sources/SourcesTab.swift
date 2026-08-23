//
//  SourcesTab.swift
//  Crucible
//
//  Browse apps across every added repository, and manage the repositories.
//

import SwiftUI

struct SourcesTab: View {

    @EnvironmentObject private var sources: SourceStore

    @State private var searchText = ""
    @State private var repoSearchText = ""
    @State private var compatibleOnly = false
    @State private var addingSource = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()

                // One list rather than a segmented control: browsing every
                // repository at once and managing the repository list are not
                // two views of the same thing, they are a destination and an
                // index. A row that pushes reads that way; a segment does not.
                List {
                    Section {
                        NavigationLink {
                            AllRepositoriesView(compatibleOnly: $compatibleOnly)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("All Repositories")
                                    Text("See all apps from your sources")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "globe")
                            }
                        }
                        .disabled(sources.sources.isEmpty)
                    }

                    Section {
                        if sources.sources.isEmpty {
                            Button { addingSource = true } label: {
                                Label("Add Repository", systemImage: "plus.circle")
                            }
                        } else {
                            ForEach(filteredRepos) { source in
                                NavigationLink {
                                    SourceDetailView(source: source)
                                } label: {
                                    SourceRow(source: source,
                                              isRefreshing: sources.refreshingSourceIDs
                                                  .contains(source.id))
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        sources.delete(source)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                            // Reordering a filtered subset can't map cleanly back
                            // onto the real array's indices, so only allow it with
                            // no search active.
                            .onMove(perform: repoSearchText.isEmpty
                                    ? { sources.move(from: $0, to: $1) } : nil)
                        }
                    } header: {
                        HStack {
                            Text("Repositories")
                            Spacer()
                            if !sources.sources.isEmpty {
                                Text("\(sources.sources.count)")
                            }
                        }
                    } footer: {
                        if sources.sources.isEmpty {
                            Text("Repositories are JSON files in AltStore's format. "
                               + "Paste the raw URL to add one.")
                        }
                    }
                }
                .searchable(text: $repoSearchText, prompt: "Search")
                .refreshable { await sources.refreshAll(force: true) }
            }
            .navigationTitle("Sources")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { addingSource = true } label: {
                        Label("Add Repository", systemImage: "plus")
                    }
                }
                if repoSearchText.isEmpty && !sources.sources.isEmpty {
                    ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                }
            }
            .sheet(isPresented: $addingSource) {
                AddSourceSheet()
            }
            .alert("Refresh failed",
                   isPresented: Binding(get: { sources.lastError != nil },
                                        set: { if !$0 { sources.lastError = nil } })) {
                Button("OK", role: .cancel) { sources.lastError = nil }
            } message: {
                Text(sources.lastError ?? "")
            }
        }
    }

    private var filteredRepos: [StoredSource] {
        let query = repoSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sources.sources }
        return sources.sources.filter {
            $0.name.localizedCaseInsensitiveContains(query)
            || ($0.subtitle ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}

// MARK: - All repositories

/// The aggregated app list, pushed from the Sources index.
struct AllRepositoriesView: View {

    @EnvironmentObject private var sources: SourceStore
    @Binding var compatibleOnly: Bool
    @State private var searchText = ""

    var body: some View {
        content
            .navigationTitle("All Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Toggle("Compatible with this device", isOn: $compatibleOnly)
                    } label: {
                        Image(systemName: compatibleOnly
                              ? "line.3.horizontal.decrease.circle.fill"
                              : "line.3.horizontal.decrease.circle")
                    }
                }
            }
    }

    @ViewBuilder private var content: some View {
        let results = sources.aggregatedApps(searchText: searchText,
                                             compatibleOnly: compatibleOnly)

        if results.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: searchText.isEmpty ? "No apps" : "No matches",
                           message: searchText.isEmpty
                             ? "The added repositories contain no apps Crucible can read."
                             : "Nothing matches \"\(searchText)\".")
        } else {
            List {
                ForEach(results) { item in
                    NavigationLink {
                        AppDetailView(browseApp: item)
                    } label: {
                        AppRow(browseApp: item)
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search apps")
            .refreshable { await sources.refreshAll(force: true) }
        }
    }
}


// MARK: - Rows

struct SourceRow: View {

    let source: StoredSource
    var isRefreshing = false

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: source.iconURL) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(
                        Image(systemName: "square.stack.3d.up")
                            .foregroundStyle(.tertiary)
                    )
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if source.isNSFW {
                        Text("18+")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    }
                }

                if let subtitle = source.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    Text("\(source.appCount) app\(source.appCount == 1 ? "" : "s")")
                    if let refreshed = source.lastRefreshed {
                        Text("·")
                        Text(refreshed.formatted(.relative(presentation: .numeric)))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if isRefreshing {
                ProgressView()
            }
        }
        .padding(.vertical, 3)
    }
}

struct AppRow: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader

    @State private var errorMessage: String?

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forBundleIdentifier: app.bundleIdentifier)
    }

    private var isDownloaded: Bool {
        library.unsigned.contains { $0.bundleIdentifier == app.bundleIdentifier }
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteAppIconView(url: app.iconURL, size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let developer = app.developerName {
                        Text(developer).lineLimit(1)
                    }
                    if let version {
                        Text("·")
                        Text(version.displayVersion)
                    }
                    Text("·")
                    Text(browseApp.sourceName).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let version, !version.isCompatibleWithCurrentDevice {
                    Label(incompatibilityReason(for: version), systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 0)

            trailingControl
        }
        .padding(.vertical, 3)
        .alert("Download failed",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder private var trailingControl: some View {
        if let job = activeJob, job.state == .downloading {
            ProgressView(value: job.fraction)
                .frame(width: 30)
        } else if let job = activeJob, case .failed = job.state {
            Button { download() } label: {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
        } else if isDownloaded {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
        } else if version != nil {
            Button { download() } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
        }
    }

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

    private func incompatibilityReason(for version: AltAppVersion) -> String {
        if let minimum = version.minOSVersion,
           !OSVersion.currentSatisfies(minimum: minimum, maximum: nil) {
            return "Requires iOS \(minimum)"
        }
        if let maximum = version.maxOSVersion {
            return "Supports up to iOS \(maximum)"
        }
        return "Not compatible with this device"
    }
}
