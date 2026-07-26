//
//  SourceDetailView.swift
//  Crucible
//

import SwiftUI

struct SourceDetailView: View {

    let source: StoredSource

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var confirmingDelete = false

    private var apps: [BrowseApp] {
        let all = sources.apps(inSource: source.id)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.app.name.localizedCaseInsensitiveContains(query)
            || $0.app.bundleIdentifier.localizedCaseInsensitiveContains(query)
            || ($0.app.developerName ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            header

            if !source.featuredAppIDs.isEmpty {
                let featured = apps.filter { source.featuredAppIDs.contains($0.app.bundleIdentifier) }
                if !featured.isEmpty {
                    Section("Featured") {
                        ForEach(featured) { item in
                            NavigationLink { AppDetailView(browseApp: item) } label: {
                                AppRow(browseApp: item, style: theme.sourceDisplayStyle)
                            }
                        }
                    }
                }
            }

            Section("\(apps.count) app\(apps.count == 1 ? "" : "s")") {
                ForEach(apps) { item in
                    NavigationLink { AppDetailView(browseApp: item) } label: {
                        AppRow(browseApp: item, style: theme.sourceDisplayStyle)
                    }
                }
            }

            Section {
                DetailRow(label: "URL", value: source.url.absoluteString)
                if let refreshed = source.lastRefreshed {
                    DetailRow(label: "Last refreshed",
                              value: refreshed.formatted(date: .abbreviated, time: .shortened))
                }
                if let website = source.website {
                    Link(destination: website) {
                        HStack {
                            Text("Website")
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Remove repository", systemImage: "trash")
                }
            }
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search this repository")
        .refreshable { await sources.refresh(source, force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if sources.refreshingSourceIDs.contains(source.id) {
                    ProgressView()
                } else {
                    Button {
                        Task { await sources.refresh(source, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .confirmationDialog("Remove \(source.name)?",
                            isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                sources.delete(source)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apps already downloaded from this repository stay in your Library.")
        }
    }

    @ViewBuilder private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let headerURL = source.headerURL {
                    RemoteImage(url: headerURL) {
                        Rectangle().fill(Color.secondary.opacity(0.1))
                    }
                    .aspectRatio(3.0 / 2.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                HStack(spacing: 12) {
                    RemoteImage(url: source.iconURL) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.secondary.opacity(0.15))
                    }
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.name).font(.headline)
                        if let subtitle = source.subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let description = source.localizedDescription {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
