//
//  BrowseComponents.swift
//  Rubidium
//
//  The rows, tiles and headers the Browse tab is assembled from, plus the
//  filtered results screen every one of them pushes.
//

import SwiftUI

// MARK: - Header

/// A section title with an optional chevron. Matches Discover's headers so
/// the two tabs read as one app, but the chevron sits against the title
/// rather than as a trailing "See All" - the title *is* the link.
struct BrowseSectionHeader: View {

    let title: String
    var subtitle: String?
    var showsChevron = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
    }
}

// MARK: - Rows

/// One heavily-modified app: its icon, how many builds exist, and who the
/// most recent one came from.
struct MostModdedRow: View {

    let entry: BrowseIndex.ModdedApp

    @EnvironmentObject private var categories: AppCategoryStore

    var body: some View {
        HStack(spacing: 12) {
            RemoteAppIconView(url: categories.iconURL(for: entry.representative.app), size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(categories.displayName(for: entry.representative.app))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(entry.buildCount) builds")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// A plain destination row with a tinted glyph, for the entries that lead
/// somewhere rather than describing an app.
struct BrowseDestinationRow: View {

    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// One unlock tier and how many builds claim it.
struct UnlockTile: View {

    let unlock: ModUnlock
    let count: Int

    /// A fixed hue per tier rather than one hashed from the name.
    ///
    /// The hash approach that Discover uses is right for category tiles,
    /// where the set is open and unknown at build time. Here the set is seven
    /// known values, and hashing put Subscription and Premium within a few
    /// degrees of each other - a grid of near-identical green tiles that
    /// looked like a rendering fault rather than a palette. Spaced by hand so
    /// adjacent tiles never collide, and ordered warm-to-cool roughly by how
    /// much the tier gives you.
    private var tint: Color {
        let hue: Double
        switch unlock {
        case .subscription: hue = 0.58   // blue
        case .premium:      hue = 0.78   // violet
        case .pro:          hue = 0.92   // magenta
        case .iap:          hue = 0.33   // green
        case .plus:         hue = 0.47   // teal
        case .gold:         hue = 0.11   // amber
        case .unlocked:     hue = 0.03   // red
        }
        return Color(hue: hue, saturation: 0.55, brightness: 0.72)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: unlock.symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)

            Spacer(minLength: 0)

            Text(unlock.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text("\(count) builds")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 108)
        .padding(12)
        .background(
            LinearGradient(colors: [tint, tint.opacity(0.6)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Results

/// The catalogue narrowed by a filter, with the facets left adjustable in
/// place so a dead end is one tap from a live one rather than a trip back.
struct BrowseResultsView: View {

    let title: String
    @State var filter: BrowseFilter

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var categories: AppCategoryStore

    @State private var results: [BrowseApp] = []
    @State private var searchText = ""

    var body: some View {
        BrowseResultsList(results: results)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search \(title)")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { filterMenu }
            }
            .onAppear(perform: rebuild)
            .onChange(of: filter) { _ in rebuild() }
            .onChange(of: searchText) { _ in rebuild() }
            .onReceive(sources.$apps) { _ in
                Task { @MainActor in rebuild() }
            }
            // Category is resolved from App Store metadata, so a category
            // filter's results grow as lookups land.
            .onReceive(categories.$revision) { _ in
                if filter.category != nil { rebuild() }
            }
    }

    private var filterMenu: some View {
        Menu {
            Toggle("Fits this iPhone", isOn: $filter.compatibleOnly)

            Menu("Unlocks") {
                Button("Any") { filter.unlock = nil }
                ForEach(ModUnlock.allCases) { unlock in
                    Button {
                        filter.unlock = unlock
                    } label: {
                        Label(unlock.title,
                              systemImage: filter.unlock == unlock ? "checkmark" : unlock.symbolName)
                    }
                }
            }

            if sources.sources.count > 1 {
                Menu("Repository") {
                    Button("All") { filter.sourceID = nil }
                    ForEach(sources.sources) { source in
                        Button(source.name) { filter.sourceID = source.id }
                    }
                }
            }
        } label: {
            Image(systemName: filter.isEmpty
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
    }

    /// Filters raw listings, then collapses to one row per app.
    ///
    /// The order matters: a bundle identifier qualifies if *any* of its
    /// listings match, and the listing kept is one that actually did - so a
    /// row that appears under "Premium Unlocked" is a build that really
    /// claims it, not merely the newest build of an app that has one
    /// somewhere.
    private func rebuild() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        var kept: [String: BrowseApp] = [:]
        for listing in sources.apps {
            guard filter.matches(listing, category: categories.category(for: listing.app))
            else { continue }
            if !query.isEmpty {
                let name = categories.displayName(for: listing.app)
                guard name.localizedCaseInsensitiveContains(query)
                        || listing.app.bundleIdentifier.localizedCaseInsensitiveContains(query)
                        || (listing.app.developerName ?? "").localizedCaseInsensitiveContains(query)
                else { continue }
            }

            let key = listing.app.bundleIdentifier
            if let existing = kept[key] {
                if Self.date(of: listing) > Self.date(of: existing) { kept[key] = listing }
            } else {
                kept[key] = listing
            }
        }

        results = kept.values.sorted {
            categories.displayName(for: $0.app)
                .localizedCaseInsensitiveCompare(categories.displayName(for: $1.app)) == .orderedAscending
        }
        categories.ensureResolving(Array(results.prefix(200)))
    }

    private static func date(of app: BrowseApp) -> Date {
        app.app.versions.compactMap(\.date).max() ?? .distantPast
    }
}

/// The shared list body: a count, then rows that push the app's detail page.
struct BrowseResultsList: View {

    let results: [BrowseApp]

    var body: some View {
        if results.isEmpty {
            EmptyStateView(icon: "line.3.horizontal.decrease.circle",
                           title: "No matches",
                           message: "Nothing in the added repositories matches this combination.")
        } else {
            List {
                Text("\(results.count) app\(results.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

                ForEach(results) { item in
                    ZStack {
                        NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                            .opacity(0)
                        AppRow(browseApp: item)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }

                Color.clear
                    .frame(height: 70)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
            .listStyle(.plain)
        }
    }
}

/// Every app that carries more than one build, most-modified first.
struct MostModdedView: View {

    let entries: [BrowseIndex.ModdedApp]

    @EnvironmentObject private var categories: AppCategoryStore

    var body: some View {
        List {
            Text("\(entries.count) apps with more than one build")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

            ForEach(entries) { entry in
                ZStack {
                    NavigationLink {
                        AvailableBuildsView(bundleIdentifier: entry.bundleIdentifier,
                                            title: categories.displayName(for: entry.representative.app))
                    } label: { EmptyView() }
                        .opacity(0)
                    MostModdedRow(entry: entry)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }

            Color.clear
                .frame(height: 70)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
        }
        .listStyle(.plain)
        .navigationTitle("Most Modded")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { categories.ensureResolving(entries.prefix(200).map(\.representative)) }
    }
}
