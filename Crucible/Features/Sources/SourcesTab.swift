//
//  SourcesTab.swift
//  Crucible
//
//  Browse apps across every added repository, and manage the repositories.
//

import SwiftUI

struct SourcesTab: View {

    private enum Mode: String, CaseIterable {
        case browse = "Browse"
        case repositories = "Repositories"
    }

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var theme: ThemeManager

    @State private var mode: Mode = .browse
    @State private var searchText = ""
    @State private var compatibleOnly = false
    @State private var addingSource = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()

                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                switch mode {
                case .browse:       browseList
                case .repositories: repositoryList
                }
            }
            .navigationTitle("Sources")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { addingSource = true } label: {
                        Label("Add Repository", systemImage: "plus")
                    }
                }
                if mode == .browse && !sources.sources.isEmpty {
                    ToolbarItem(placement: .navigationBarLeading) {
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

    // MARK: Browse

    @ViewBuilder private var browseList: some View {
        let results = sources.aggregatedApps(searchText: searchText,
                                             compatibleOnly: compatibleOnly)

        if sources.sources.isEmpty {
            EmptyStateView(icon: "square.stack.3d.up",
                           title: "No repositories",
                           message: "Add an AltStore or SideStore repository to browse apps.") {
                Button("Add Repository") { addingSource = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if results.isEmpty {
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
                        AppRow(browseApp: item, style: theme.sourceDisplayStyle)
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search apps and repositories")
            .refreshable { await sources.refreshAll(force: true) }
        }
    }

    // MARK: Repositories

    @ViewBuilder private var repositoryList: some View {
        if sources.sources.isEmpty {
            EmptyStateView(icon: "tray",
                           title: "No repositories",
                           message: "Repositories are JSON files in AltStore's format. "
                                  + "Paste the raw URL to add one.") {
                Button("Add Repository") { addingSource = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                ForEach(sources.sources) { source in
                    NavigationLink {
                        SourceDetailView(source: source)
                    } label: {
                        SourceRow(source: source,
                                  isRefreshing: sources.refreshingSourceIDs.contains(source.id))
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            sources.delete(source)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                .onMove { sources.move(from: $0, to: $1) }
            }
            .listStyle(.insetGrouped)
            .refreshable { await sources.refreshAll(force: true) }
            .toolbar { EditButton() }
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
    var style: SourceDisplayStyle = .compact

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteAppIconView(url: app.iconURL, size: style == .detailed ? 62 : 50)

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                if let developer = app.developerName {
                    Text(developer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if style == .detailed,
                   let description = app.subtitle ?? app.localizedDescription {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(.top, 1)
                } else if let subtitle = app.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let version {
                        Text(version.displayVersion)
                        if version.size > 0 {
                            Text("·")
                            Text(version.formattedSize)
                        }
                    }
                    Text("·")
                    Text(browseApp.sourceName).lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 1)

                if let version, !version.isCompatibleWithCurrentDevice {
                    Label(incompatibilityReason(for: version), systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, style == .detailed ? 6 : 3)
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
