//
//  RepositoriesView.swift
//  Rubidium
//
//  The repository index: add, reorder, refresh and remove the sources apps
//  come from.
//
//  No longer a tab. Browse took over the job of exploring the catalogue, and
//  what is left here is plumbing - real, necessary, and not something anyone
//  navigates to more than once, so it sits one row deep behind Browse rather
//  than holding a fifth of the tab bar.
//

import SwiftUI

struct RepositoriesView: View {

    @EnvironmentObject private var sources: SourceStore

    @State private var repoSearchText = ""
    @State private var compatibleOnly = false
    @State private var addingSource = false

    var body: some View {
        VStack(spacing: 0) {
                // The expiry banner lives on Discover now: it is the landing
                // tab, and a warning nobody navigates to is not a warning.

                if sources.sources.isEmpty {
                    Spacer()
                    VStack(spacing: 14) {
                        Image(systemName: "globe")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No Repositories")
                            .font(.title3.bold())
                        Button("Add Repository") { addingSource = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    // One list rather than a segmented control: browsing every
                    // repository at once and managing the repository list are
                    // not two views of the same thing, they are a
                    // destination and an index. A row that pushes reads that
                    // way; a segment does not.
                    //
                    // Discover now owns cross-repo exploration, so this tab's
                    // job narrowed to the repositories themselves - which
                    // means the row can afford to actually show what a
                    // repository is (its header art, its own words about
                    // itself) instead of just naming it.
                    List {
                        Section {
                            NavigationLink {
                                AllRepositoriesView(compatibleOnly: $compatibleOnly)
                            } label: {
                                AllRepositoriesCard(repoCount: sources.sources.count,
                                                    appCount: totalAppCount)
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }

                        Section {
                            ForEach(filteredRepos) { source in
                                NavigationLink {
                                    SourceDetailView(source: source)
                                } label: {
                                    SourceCard(source: source,
                                              isRefreshing: sources.refreshingSourceIDs.contains(source.id))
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
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        sources.delete(source)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                            }
                            // Reordering a filtered subset can't map cleanly back
                            // onto the real array's indices, so only allow it with
                            // no search active.
                            .onMove(perform: repoSearchText.isEmpty
                                    ? { sources.move(from: $0, to: $1) } : nil)
                        }

                        Color.clear
                            .frame(height: 70)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .searchable(text: $repoSearchText, prompt: "Search")
                    .refreshable { await sources.refreshAll(force: true) }
                }
            }
        .navigationTitle("Repositories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { addingSource = true } label: {
                        ZStack {
                            Circle().fill(Color(.tertiarySystemFill))
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.tint)
                        }
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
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

    private var filteredRepos: [StoredSource] {
        let query = repoSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sources.sources }
        return sources.sources.filter {
            $0.name.localizedCaseInsensitiveContains(query)
            || ($0.subtitle ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    private var totalAppCount: Int {
        sources.sources.reduce(0) { $0 + $1.appCount }
    }
}

// MARK: - All repositories

/// The aggregated app list, pushed from the Sources index.
struct AllRepositoriesView: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var categories: AppCategoryStore
    @Binding var compatibleOnly: Bool
    @State private var searchText = ""

    /// Held rather than derived in `body`.
    ///
    /// `aggregatedApps` dedupes every app across every repository and sorts the
    /// result, and `categorySections` then buckets all of it through
    /// AppCategoryStore. Computing those inline meant paying for both on every
    /// body pass - on every keystroke, and once per resolved lookup for as long
    /// as background resolution ran. CategoryAppsView takes its list
    /// pre-resolved for the same reason.
    @State private var results: [BrowseApp] = []
    @State private var sections: [CategorySection] = []

    private struct CategorySection: Identifiable {
        let name: String
        let apps: [BrowseApp]
        var id: String { name }
    }

    var body: some View {
        content
            .onAppear(perform: rebuildResults)
            .onChange(of: searchText) { _ in rebuildResults() }
            .onChange(of: compatibleOnly) { _ in rebuildResults() }
            // Hopped: `@Published` fires on `willSet`, so `sources.apps` still
            // holds the previous array inside this closure.
            .onReceive(sources.$apps) { _ in
                Task { @MainActor in rebuildResults() }
            }
            // Resolution moves which bucket an app falls into, nothing else -
            // so it re-buckets without re-deduping the catalogue.
            .onReceive(categories.$revision) { _ in rebuildSections() }
            .navigationTitle("All Repositories")
            .navigationBarTitleDisplayMode(.large)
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

    private func rebuildResults() {
        results = sources.aggregatedApps(searchText: searchText,
                                         compatibleOnly: compatibleOnly)
        rebuildSections()
    }

    private func rebuildSections() {
        // A search shows a flat relevance-ordered list, so there is nothing to
        // bucket and no reason to keep paying for it while one is active.
        sections = searchText.isEmpty ? categorySections(of: results) : []
    }

    @ViewBuilder private var content: some View {
        if results.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: searchText.isEmpty ? "No apps" : "No matches",
                           message: searchText.isEmpty
                             ? "The added repositories contain no apps Rubidium can read."
                             : "Nothing matches \"\(searchText)\".")
        } else if searchText.isEmpty {
            // Category sections make sense browsing the whole repo; once the
            // user is searching, a flat relevance-ordered list serves them
            // better than hunting through sections for a known name.
            List {
                Text("\(results.count) app\(results.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))

                ForEach(sections) { section in
                    Section(section.name) {
                        ForEach(section.apps) { item in
                            ZStack {
                                NavigationLink(destination: AppDetailView(browseApp: item)) { EmptyView() }
                                    .opacity(0)
                                AppRow(browseApp: item)
                            }
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search apps")
            .refreshable { await sources.refreshAll(force: true) }
            .onAppear { categories.ensureResolving(results) }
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
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search apps")
            .refreshable { await sources.refreshAll(force: true) }
        }
    }

    /// Groups apps by category, keeping "Other" last and everything else
    /// sorted alphabetically - most-populous-first would jitter around as
    /// background resolution promotes apps out of the keyword guess.
    private func categorySections(of apps: [BrowseApp]) -> [CategorySection] {
        var buckets: [String: [BrowseApp]] = [:]
        for app in apps {
            buckets[categories.category(for: app.app), default: []].append(app)
        }
        return buckets.keys.sorted { lhs, rhs in
            if lhs == AppCategorizer.fallback { return false }
            if rhs == AppCategorizer.fallback { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }.map { name in
            CategorySection(name: name, apps: buckets[name] ?? [])
        }
    }
}


// MARK: - Repository cards

/// A repository's own colour, falling back to a name-derived hash the same
/// way Discover's tint works - so a source with no configured `tintColor`
/// still reads as a distinct card instead of a grey one.
private func repoTint(_ source: StoredSource) -> Color {
    if let hex = source.tintColor, !hex.isEmpty { return Color(hex: hex) }
    return DiscoverTint.color(for: source.name, saturation: 0.5, brightness: 0.65)
}

private let sourceCardDateStyle: Date.RelativeFormatStyle = {
    var style = Date.RelativeFormatStyle()
    style.presentation = .named
    return style
}()

/// The entry point into cross-repo browsing, styled like the repository
/// cards it sits above rather than like a plain list row - it is one more
/// destination in this list, not a different kind of thing.
struct AllRepositoriesCard: View {

    let repoCount: Int
    let appCount: Int

    // A gradient needs the colour itself, not a ShapeStyle - see `themeAccent`.
    @Environment(\.themeAccent) private var accent

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                LinearGradient(colors: [accent.opacity(0.85), accent.opacity(0.45)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("All Repositories")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                // "builds", not "apps": this counts listings, and Browse
                // now draws the distinction out loud - one app carries
                // hundreds of them.
                Text(repoCount > 1
                     ? "\(appCount) builds across \(repoCount) repositories"
                     : "\(appCount) build\(appCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }
}

/// One repository, led by its own header art the way an editorial source
/// card would be rather than by a plain icon-and-name row - a repository has
/// a personality (`headerURL`, `tintColor`, its own description) that a flat
/// list threw away.
struct SourceCard: View {

    let source: StoredSource
    var isRefreshing: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(source.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if source.isNSFW {
                        Text("18+")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.red))
                    }
                    Spacer(minLength: 0)
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let text = source.subtitle ?? source.localizedDescription, !text.isEmpty {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 4) {
                    Text("\(source.appCount) build\(source.appCount == 1 ? "" : "s")")
                    if let lastRefreshed = source.lastRefreshed {
                        Text("·")
                        Text("Updated \(lastRefreshed, format: sourceCardDateStyle)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
            .padding(12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    @ViewBuilder private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            if let headerURL = source.headerURL {
                RemoteImage(url: headerURL) {
                    LinearGradient(colors: [repoTint(source).opacity(0.85), repoTint(source).opacity(0.35)],
                                   startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                }
                .frame(height: 92)
                .clipped()
                // Header photography reads fine on its own, but the icon
                // sitting on top of it needs a floor of contrast whatever
                // the photo's own colours happen to be.
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.35)],
                                        startPoint: .center, endPoint: .bottom))
            } else {
                LinearGradient(colors: [repoTint(source).opacity(0.85), repoTint(source).opacity(0.35)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                .frame(height: 92)
            }

            RemoteImage(url: source.iconURL) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(
                        Image(systemName: "square.stack.3d.up")
                            .foregroundStyle(.tertiary)
                    )
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.9), lineWidth: 2)
            )
            .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
            .padding(12)
        }
    }
}

struct AppRow: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var categories: AppCategoryStore

    @State private var errorMessage: String?

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forListing: app.name,
                       sourceName: browseApp.sourceName,
                       bundleIdentifier: app.bundleIdentifier)
    }

    /// Whether *this* listing has been downloaded - not whether some other mod
    /// sharing its bundle identifier has. The broader test painted the
    /// "already downloaded" checkmark across every mod of an app as soon as one
    /// of them was fetched, and took their GET buttons away with it.
    private var isDownloaded: Bool {
        !library.unsignedOriginals(forListing: app.name,
                                   sourceName: browseApp.sourceName,
                                   bundleIdentifier: app.bundleIdentifier).isEmpty
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteAppIconView(url: categories.iconURL(for: app), size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(categories.displayName(for: app))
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
                Text("GET")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(.tertiarySystemFill)))
            }
            .buttonStyle(.plain)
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
