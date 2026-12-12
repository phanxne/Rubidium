//
//  RepositoriesSheet.swift
//  Rubidium
//
//  Where repositories live now: behind the globe button in Discover's
//  navigation bar.
//
//  They were a tab, then a row inside Browse, and both gave an index more
//  prominence than an index earns. A repository is not something anyone
//  browses - it is a switch and an address. So this is a management sheet:
//  add one, turn one off, look inside one, throw one away.
//
//  Switching a repository off is not the same as deleting it. Deleting throws
//  away a catalogue that has to be fetched again; a switch is reversible and
//  instant, and it is what someone actually wants when a repo is noisy or
//  duplicates another. See `SourceStore.disabledSourceIDs` for where the state
//  lives and why it is not in Core Data.
//

import SwiftUI

struct RepositoriesSheet: View {

    @EnvironmentObject private var sources: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var addingSource = false
    @State private var query = ""

    var body: some View {
        NavStack {
            // The list stays in the hierarchy and the empty state is laid over
            // it. Swapping the list out for the empty state while a swipe to
            // delete was still animating left the sheet blank until it was
            // closed and opened again.
            list
            .overlay {
                if sources.sources.isEmpty {
                    emptyState
                }
            }
            .navigationTitle("Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .tint(.primary)
                }
                // Reorder handles only appear in edit mode. Reordering a
                // filtered subset cannot map back, so Edit is offered only
                // when unfiltered and there is something to reorder.
                ToolbarItem(placement: .navigationBarTrailing) {
                    if query.isEmpty && sources.sources.count > 1 {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { addingSource = true } label: {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Add Repository")
                }
            }
            .sheet(isPresented: $addingSource) { AddSourceSheet() }
            .alert("Refresh failed",
                   isPresented: Binding(get: { sources.lastError != nil },
                                        set: { if !$0 { sources.lastError = nil } })) {
                Button("OK", role: .cancel) { sources.lastError = nil }
            } message: {
                Text(sources.lastError ?? "")
            }
        }
    }

    // MARK: List

    private var filtered: [StoredSource] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sources.sources }
        return sources.sources.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
            || ($0.subtitle ?? "").localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            if sources.sources.count > 6 {
                SearchField(text: $query, prompt: "Search repositories")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            List {
                ForEach(filtered) { source in
                    RepositoryRow(source: source)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                sources.delete(source)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button {
                                Task { await sources.refresh(source, force: true) }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            if let website = source.website {
                                Link(destination: website) {
                                    Label("Visit Website", systemImage: "safari")
                                }
                            }
                            Button(role: .destructive) {
                                sources.delete(source)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                // Reordering a filtered subset cannot map back onto the real
                // array's indices, so it is only offered unfiltered.
                .onMove(perform: query.isEmpty ? { sources.move(from: $0, to: $1) } : nil)
            }
            .listStyle(.insetGrouped)
            .refreshable { await sources.refreshAll(force: true) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "globe.desk")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No Repositories")
                .font(.title3.bold())
            Text("Add one and its whole catalogue shows up in Discover.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button("Add a Repository") { addingSource = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

/// A repository, its switch, and a way into it.
///
/// The navigation is a hidden link in the row's background, driven by a tap
/// gesture on the row's own content, rather than a `NavigationLink` wrapping
/// that content. Siblings were tried first and do not work: a link and a
/// control side by side in one row still contend for the same touches, and
/// the link wins every one of them - the switch here could not be flipped at
/// all, at any point along its length. `navigationDestination` would express
/// this directly and is iOS 16; this is its iOS 15 equivalent.
private struct RepositoryRow: View {

    let source: StoredSource

    @EnvironmentObject private var sources: SourceStore

    @State private var isShowingDetail = false

    private var isEnabled: Bool { sources.isEnabled(source) }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                isShowingDetail = true
            } label: {
                HStack(spacing: 12) {
                    icon

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(source.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(isEnabled ? .primary : .secondary)
                                .lineLimit(1)
                            if source.isNSFW {
                                Text("18+")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.red))
                            }
                        }

                        HStack(spacing: 4) {
                            Text("\(source.appCount) build\(source.appCount == 1 ? "" : "s")")
                            if sources.refreshingSourceIDs.contains(source.id) {
                                Text("· Refreshing…")
                            } else if let lastRefreshed = source.lastRefreshed {
                                Text("· Updated \(lastRefreshed, format: repositoryDateStyle)")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(get: { isEnabled },
                                     set: { sources.setEnabled($0, for: source) }))
                .labelsHidden()
        }
        .background(
            NavigationLink(isActive: $isShowingDetail) {
                SourceDetailView(source: source)
            } label: {
                EmptyView()
            }
            .opacity(0)
        )
    }

    private var icon: some View {
        RemoteImage(url: source.iconURL) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [repoTint(source).opacity(0.9),
                                              repoTint(source).opacity(0.5)],
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .overlay(
                    Image(systemName: "globe.desk.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                )
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(isEnabled ? 1 : 0.4)
        .saturation(isEnabled ? 1 : 0)
    }
}

/// A repository's own colour, falling back to a name-derived hash the same way
/// Discover's tint works - so a source with no configured `tintColor` still
/// reads as itself rather than as a grey square.
private func repoTint(_ source: StoredSource) -> Color {
    if let hex = source.tintColor, !hex.isEmpty { return Color(hex: hex) }
    return DiscoverTint.color(for: source.name, saturation: 0.5, brightness: 0.65)
}

private let repositoryDateStyle: Date.RelativeFormatStyle = {
    var style = Date.RelativeFormatStyle()
    style.presentation = .named
    return style
}()
