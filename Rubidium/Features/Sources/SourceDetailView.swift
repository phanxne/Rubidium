//
//  SourceDetailView.swift
//  Rubidium
//

import SwiftUI

struct SourceDetailView: View {

    let source: StoredSource

    @EnvironmentObject private var sources: SourceStore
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
            Text("\(apps.count) app\(apps.count == 1 ? "" : "s")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

            if !source.featuredAppIDs.isEmpty {
                let featured = apps.filter { source.featuredAppIDs.contains($0.app.bundleIdentifier) }
                if !featured.isEmpty {
                    Section("Featured") {
                        ForEach(featured) { item in
                            ZStack {
                                NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                                    .opacity(0)
                                AppRow(browseApp: item)
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(apps) { item in
                    ZStack {
                        NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                            .opacity(0)
                        AppRow(browseApp: item)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            }

            Section {
                if let description = source.localizedDescription {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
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
        .navigationBarTitleDisplayMode(.large)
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
                    .accessibilityLabel("Refresh")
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
}
