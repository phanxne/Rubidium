//
//  SourcesTab.swift
//  Rubidium
//
//  What Discover becomes in Dumb Mode: the repositories, and nothing arranged.
//
//  Discover's whole premise is that a bundle identifier is the app and the
//  listings under it are versions of it, which is what lets one Instagram row
//  stand for three hundred builds. That is the right shape for choosing and
//  the wrong one for someone who knows exactly which file they came for - so
//  this offers the other shape: a repository, its listings, in the order it
//  published them, each on its own.
//
//  Deliberately thin. Tapping a repository pushes `SourceDetailView`, which
//  already lists a source's listings flat and already searches them, so this
//  screen is the list of repositories and the button that adds one.
//

import SwiftUI

struct SourcesTab: View {

    @EnvironmentObject private var sources: SourceStore

    @State private var isAddingSource = false

    private var enabled: [StoredSource] {
        sources.sources.filter { sources.isEnabled($0) }
    }

    var body: some View {
        NavStack {
            Group {
                if sources.sources.isEmpty {
                    empty
                } else {
                    list
                }
            }
            .navigationTitle("Sources")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { isAddingSource = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAddingSource) {
                AddSourceSheet()
            }
            .refreshable { await sources.refreshAll(force: true) }
        }
    }

    private var list: some View {
        List {
            ForEach(enabled) { source in
                NavigationLink {
                    SourceDetailView(source: source)
                } label: {
                    row(for: source)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hiddenScrollIndicators()
    }

    private func row(for source: StoredSource) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: source.iconURL) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DiscoverTint.color(for: source.name, saturation: 0.5, brightness: 0.65))
                    .overlay(
                        Image(systemName: "globe.desk.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    )
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                    .font(.body)
                    .lineLimit(1)
                Text(appCountLabel(for: source))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 56)
    }

    private func appCountLabel(for source: StoredSource) -> String {
        let count = sources.apps(inSource: source.id).count
        return "\(count) listing\(count == 1 ? "" : "s")"
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe.desk")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No Sources Yet")
                .font(.title3.bold())
            Text("Add a repository and everything it publishes shows up here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
