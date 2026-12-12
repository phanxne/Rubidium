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

    /// One presentation at a time, driven by a value rather than by a pair of
    /// booleans. Two `.sheet` modifiers on one view is a SwiftUI trap: the
    /// second shadows the first, and the sheet that does present comes up
    /// inert - it draws, but nothing inside it takes a touch.
    private enum Presented: String, Identifiable {
        case addSource
        case repositories

        var id: String { rawValue }
    }

    @State private var presented: Presented?

    private var enabled: [StoredSource] {
        sources.sources.filter { sources.isEnabled($0) }
    }

    var body: some View {
        NavStack {
            Group {
                if sources.sources.isEmpty {
                    empty
                } else if enabled.isEmpty {
                    allDisabled
                } else {
                    list
                }
            }
            .navigationTitle("Sources")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { presented = .addSource } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Source")
                }
                // Dumb Mode replaces Discover with this screen, and Discover
                // was the only way to reach the switches - so without this a
                // source switched off before the mode was turned on could
                // never be switched back on.
                ToolbarItem(placement: .primaryAction) {
                    Button { presented = .repositories } label: {
                        Image(systemName: "switch.2")
                    }
                    .accessibilityLabel("Manage Sources")
                }
            }
            .sheet(item: $presented) { sheet in
                switch sheet {
                case .addSource:    AddSourceSheet()
                case .repositories: RepositoriesSheet()
                }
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
                        Image(systemName: CompatibleSymbol.name("globe.desk.fill"))
                            .font(.headline)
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
        message(title: "No Sources Yet",
                detail: "Add a repository and everything it publishes shows up here.",
                actionTitle: "Add a Source") { presented = .addSource }
    }

    /// Distinct from `empty` on purpose: the list is drawn from the *enabled*
    /// sources, so with every switch off this screen - which in Dumb Mode is
    /// the app's main screen - was blank with nothing to read and nothing to
    /// tap.
    private var allDisabled: some View {
        message(title: "Every Source Is Switched Off",
                detail: "Turn one back on to browse what it publishes.",
                actionTitle: "Manage Sources") { presented = .repositories }
    }

    private func message(title: String,
                         detail: String,
                         actionTitle: String,
                         action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Image(systemName: CompatibleSymbol.name("globe.desk"))
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.bold())
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button(actionTitle, action: action)
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
