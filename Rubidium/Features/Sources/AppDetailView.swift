//
//  AppDetailView.swift
//  Rubidium
//

import SwiftUI

struct AppDetailView: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var tweakCatalog: TweakCatalogStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var appMetadata: AppCategoryStore
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var preferences: Preferences
    @Environment(\.openURL) private var openURL

    @State private var selectedVersion: AltAppVersion?
    @State private var subtitleIndex = 0
    @State private var isPickingVariant = false

    /// Editorial content borrowed from another listing of the same app.
    /// See `loadSiblingContent`.
    @State private var sibling = SiblingContent()

    /// Drives the header subtitle alternating between the App Store developer
    /// and the category, the way the App Store's own header cycles metadata.
    private let subtitleTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    @State private var errorMessage: String?
    /// Whether the header, and the Get button in it, has scrolled up under the
    /// navigation bar - at which point the bar carries the icon and a Get of
    /// its own, as the App Store's does.
    @State private var headerIsUnderBar = false
    @Environment(\.themeAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var isInstallingModified = false
    @State private var modInstallError: String?
    @State private var pendingModifiedSign: ModifiedSignRequest?

    private struct ModifiedSignRequest: Identifiable {
        let item: LibraryItem
        let tweakIDs: [UUID]
        var id: UUID { item.id }
    }

    private enum ModInstallError: LocalizedError {
        case downloadFailed(String)
        var errorDescription: String? {
            if case .downloadFailed(let message) = self { return message }
            return nil
        }
    }

    private var app: AltApp { browseApp.app }

    private var version: AltAppVersion? {
        selectedVersion ?? app.latestCompatibleVersion
    }

    /// A matching unsigned original already in the Library, if any.
    ///
    /// Scoped to *this* listing rather than to the bundle identifier: one
    /// identifier covers dozens of separately curated mods, so matching on it
    /// alone would hand some other curator's file to the "install with mods"
    /// flow instead of this listing's own.
    ///
    /// Within the listing it still prefers an exact version match but falls
    /// back to any build of it: the repository's declared version and the IPA's
    /// real CFBundleShortVersionString often disagree, and offering a redundant
    /// re-download because of that is worse than being slightly imprecise.
    private var existingDownload: LibraryItem? {
        library.downloadedOriginal(forListing: app.name,
                                   sourceName: browseApp.sourceName,
                                   bundleIdentifier: app.bundleIdentifier,
                                   version: version?.version)
    }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forListing: app.name,
                       sourceName: browseApp.sourceName,
                       bundleIdentifier: app.bundleIdentifier)
    }

    /// Real App Store data for this bundle ID, once resolved - a repo curator
    /// name and empty description are common; this is Apple's own record of
    /// the app, when the app has a public App Store listing at all.
    private var storeMetadata: AppStoreMetadata? {
        appMetadata.metadata(for: app.bundleIdentifier)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Header and stat strip share one container so the gap
                // between them is this block's own padding rather than the
                // outer stack's much larger inter-section spacing.
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                            .background(
                                GeometryReader { proxy in
                                    let bottom = proxy.frame(in: .global).maxY
                                    Color.clear
                                        .onAppear { updateHeaderPosition(bottom) }
                                        .onChange(of: bottom) { updateHeaderPosition($0) }
                                })
                        actionDetails
                    }
                    .padding(.horizontal, 20)
                    // The icon sits clear of the back chevron rather than
                    // under it. Halving this tucked the two together and made
                    // the page read as one crowded block from the first pixel.
                    .padding(.top, 18)
                    .padding(.bottom, 22)

                    if hasStatStrip {
                        statStrip
                    }
                }

                if tweakCatalog.hasTweaks(forBundleIdentifier: app.bundleIdentifier) {
                    modInstallSection
                }


                if !previewScreenshots.isEmpty {
                    ScreenshotCarousel(screenshots: previewScreenshots)
                }

                if let description = descriptionText { descriptionSection(description) }

                if let version { versionSection(version) }

                if !permissions.isEmpty { permissionsSection }

                informationSection
            }
            // Without this the whole page sizes to its widest *intrinsic*
            // child - the header's icon plus title column, about 285pt - and
            // every section below silently inherits that width instead of the
            // screen's. It reads as a stat strip that will not centre, but it
            // is really the description wrapping early, the information rows
            // ending short of the margin, and the strip hugging left, all from
            // one cause.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .navigationBarTitleDisplayMode(.inline)
        // The whole page belongs to one app, so with Dynamic Accent Color on
        // every action on it - Get, Sign, Install, Show more - takes the
        // app's own colour.
        .appAccent(iconURL: appMetadata.iconURL(for: app))
        .onAppear(perform: loadSiblingContent)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if headerIsUnderBar {
                    RemoteAppIconView(url: appMetadata.iconURL(for: app), size: 28)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if headerIsUnderBar { barAction }
                // Ink rather than accent, to sit alongside the back chevron
                // as a peer rather than reading as the page's main action.
                ShareButton(item: shareText)
                    .tint(.primary)
            }
        }
        .sheet(isPresented: $isPickingVariant) {
            ModPickerSheet(bundleIdentifier: app.bundleIdentifier,
                           preferred: browseApp) { listing, chosen in
                // The page stays bound to this listing, so a build that belongs
                // to another listing must not become the page's version: the
                // header, What's New and Install Modified would pair it with
                // this listing's app and source.
                if listing.rowID == browseApp.rowID { selectedVersion = chosen }
                download(app: listing.app, version: chosen, sourceName: listing.sourceName)
            }
        }
        .sheet(item: $pendingModifiedSign) { request in
            PrepareSignSheet(item: request.item, presetTweakIDs: request.tweakIDs)
        }
        .alert("Couldn't install modified app",
               isPresented: Binding(get: { modInstallError != nil },
                                    set: { if !$0 { modInstallError = nil } })) {
            Button("OK", role: .cancel) { modInstallError = nil }
        } message: {
            Text(modInstallError ?? "")
        }
        .alert("Download failed",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            appMetadata.ensureResolving(bundleIdentifier: app.bundleIdentifier)
            appMetadata.ensureResolvingChart(bundleIdentifier: app.bundleIdentifier)
        }
        .onReceive(subtitleTimer) { _ in
            guard subtitleOptions.count > 1 else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                subtitleIndex = (subtitleIndex + 1) % subtitleOptions.count
            }
        }
    }

    private var shareText: String {
        "\(appMetadata.displayName(for: app)) — \(app.bundleIdentifier)"
    }

    /// What the header line under the title cycles through: the app's real
    /// publisher and its category. Falls back to the repo's own subtitle
    /// while (or if) the App Store lookup never resolves.
    private var subtitleOptions: [String] {
        var options: [String] = []
        if let developer = storeMetadata?.artistName { options.append(developer) }
        if let category = storeMetadata?.primaryGenreName { options.append(category) }
        guard options.isEmpty else { return options }

        // Nothing resolved, which is the normal case for a mod: fall back down
        // the same ladder the rest of the page uses - the repository's own
        // subtitle, then whoever it credits, then the keyword guess. An empty
        // line here left the title floating above a gap where the App Store
        // puts the publisher.
        if let subtitle = app.subtitle ?? sibling.subtitle, !subtitle.isEmpty {
            options.append(subtitle)
        }
        if let developer = app.developerName ?? sibling.developerName, !developer.isEmpty {
            options.append(developer)
        }
        if options.isEmpty { options.append(appMetadata.category(for: app)) }
        return options
    }

    /// What another listing of this same app carries that this one does not.
    ///
    /// The feed shows one listing per bundle identifier, chosen by release
    /// date, and that winner is routinely a bare repost: no screenshots, a
    /// one-line curator note for a description, no declared permissions. The
    /// data is not missing from the repositories - a sibling listing of the
    /// very same app has all three - it was just dropped by the dedupe. Of the
    /// AltStore source's own apps, every one publishes screenshots, and the
    /// page for them came out empty because a mirror of the same bundle
    /// identifier sorted first.
    ///
    /// So the page falls back to its siblings for the parts that describe the
    /// *app* rather than this particular build. Version, size, date, notes and
    /// source are never borrowed: those are facts about this build and taking
    /// them from another listing would be a lie.
    private struct SiblingContent {
        var screenshots: [Screenshot] = []
        var description: String?
        var permissions = AltAppPermissions()
        var subtitle: String?
        var developerName: String?
    }

    /// Scanned once on appear rather than per body pass: the catalogue behind
    /// this can be fifteen thousand listings.
    private func loadSiblingContent() {
        var content = SiblingContent()
        for build in sources.builds(forBundleIdentifier: app.bundleIdentifier) {
            guard build.rowID != browseApp.rowID else { continue }
            let other = build.app

            if content.screenshots.isEmpty {
                content.screenshots = other.screenshots.forCurrentDevice()
            }
            if content.description == nil,
               let text = other.localizedDescription, !text.isEmpty {
                content.description = text
            }
            if content.permissions.isEmpty, !other.permissions.isEmpty {
                content.permissions = other.permissions
            }
            // Only a real subtitle. Sources routinely put the whole
            // description in this field, and a borrowed paragraph under the
            // title reads far worse than no subtitle at all.
            if content.subtitle == nil, let text = other.subtitle,
               !text.isEmpty, text.count <= 90, !text.contains("\n") {
                content.subtitle = text
            }
            if content.developerName == nil,
               let text = other.developerName, !text.isEmpty {
                content.developerName = text
            }
        }
        sibling = content
    }

    /// The permissions to show: this listing's own where it declares any,
    /// otherwise a sibling's.
    private var permissions: AltAppPermissions {
        app.permissions.isEmpty ? sibling.permissions : app.permissions
    }

    /// Apple's own copy wins here: a repo's description is very often a wall
    /// of curator notes and emoji rather than a description of the app.
    private var descriptionText: String? {
        let candidates = [storeMetadata?.storeDescription,
                          app.localizedDescription,
                          sibling.description]
        return candidates.compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Repo-declared screenshots when present, otherwise the App Store's own
    /// - most repos either omit screenshots entirely or link stale ones.
    private var previewScreenshots: [Screenshot] {
        let declared = app.screenshots.forCurrentDevice()
        if !declared.isEmpty { return declared }
        if !sibling.screenshots.isEmpty { return sibling.screenshots }
        return (storeMetadata?.screenshotURLs ?? []).map {
            Screenshot(url: $0, width: nil, height: nil)
        }
    }

    // MARK: Header

    /// Icon on the left, and a right column that stacks title, subtitle, then
    /// the action pill - the App Store puts the button *under* the subtitle
    /// inside that column, not opposite the icon.
    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            // The column beside the icon is too narrow for text this size:
            // the name, subtitle and Get ran over one another inside the
            // icon's height. Stacked, each line gets the full width and the
            // header is as tall as its text.
            VStack(alignment: .leading, spacing: 12) {
                RemoteAppIconView(url: appMetadata.iconURL(for: app), size: 118)

                Text(appMetadata.displayName(for: app))
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle = subtitleOptions[safe: subtitleIndex] {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(subtitle)
                        .transition(.opacity)
                }

                headerActions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 16) {
                RemoteAppIconView(url: appMetadata.iconURL(for: app), size: 118)

                VStack(alignment: .leading, spacing: 0) {
                    Text(appMetadata.displayName(for: app))
                        .font(.title2.bold())
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle = subtitleOptions[safe: subtitleIndex] {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            // One line, as the App Store keeps it: a two-line name
                            // plus a two-line subtitle and the pill is taller than
                            // the icon, and the pill then rode up over the text.
                            .lineLimit(1)
                            .padding(.top, 3)
                            .id(subtitle)
                            .transition(.opacity)
                    }

                    Spacer(minLength: 4)

                    headerActions
                }
                .frame(height: 118, alignment: .topLeading)
            }
        }
    }

    private var headerActions: some View {
        HStack(spacing: 10) {
            headerTrailingControl

            if app.isPatreonGated {
                Text("Patreon\nOnly")
                    // 10pt sat under the 11pt iOS minimum legible size.
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    /// Under the bar once the header's bottom edge passes the bar's own: about
    /// 110 pt down the screen, status bar included.
    private func updateHeaderPosition(_ bottom: CGFloat) {
        let under = bottom < 110
        guard under != headerIsUnderBar else { return }
        withAnimation(.easeInOut(duration: 0.2)) { headerIsUnderBar = under }
    }

    /// Get, small, for the navigation bar once the header's has scrolled away.
    @ViewBuilder private var barAction: some View {
        if let job = activeJob, job.state == .downloading {
            GetProgressRing(fraction: job.fraction, onStop: { downloader.cancel(job) })
                .frame(width: 28, height: 28)
        } else {
            Button { getOrSign() } label: {
                Text(existingDownload != nil ? "Sign" : "Get")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(Capsule().fill(version != nil ? AnyShapeStyle(accent.behindWhiteText)
                                                              : AnyShapeStyle(Color.gray)))
            }
            .buttonStyle(.plain)
            .disabled(version == nil)
        }
    }

    @ViewBuilder private var headerTrailingControl: some View {
        if let job = activeJob, job.state == .downloading {
            GetProgressRing(fraction: job.fraction, onStop: { downloader.cancel(job) })
        } else {
            storeButton(title: existingDownload != nil ? "Sign" : "Get",
                        enabled: version != nil || existingDownload != nil) {
                getOrSign()
            }
        }
    }

    /// The App Store's pill shape, in Rubidium's own accent rather than
    /// Apple's blue: this is the page's one primary action and it should read
    /// as this app's, not as a transplanted App Store control. Disabled fades
    /// to gray rather than losing the shape.
    private func storeButton(title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // At least 74 x 32, and wider when the text needs it: a fixed
            // width cut "Get" to "G..." at the accessibility sizes.
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 16)
                .frame(minWidth: 74, minHeight: 32)
                .background(Capsule().fill(enabled ? AnyShapeStyle(accent.behindWhiteText)
                                                  : AnyShapeStyle(Color.gray)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: Stat strip

    /// Rating, chart position, size. Each column is caps label on top, the
    /// value in the middle, a smaller detail line underneath, and the row
    /// scrolls sideways so a column never has to squeeze to fit.
    ///
    /// The chart column only appears for an app that genuinely places in its
    /// genre's top-free chart - a real position from Apple's public feed, not
    /// a rank invented from repo-local data.
    private var hasStatStrip: Bool { !stats.isEmpty }

    private var chartPosition: Int? {
        appMetadata.chartPosition(for: app.bundleIdentifier)
    }

    /// Size split into number and unit so they can stack the way the App
    /// Store stacks them ("88" over "MB").
    private var sizeParts: (value: String, unit: String)? {
        let bytes: Int64
        if let version, version.size > 0 {
            bytes = version.size
        } else if let stored = storeMetadata?.fileSizeBytes, stored > 0 {
            bytes = stored
        } else {
            return nil
        }

        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let pieces = formatted.split(separator: " ")
        guard pieces.count == 2 else { return (formatted, "") }
        return (String(pieces[0]), String(pieces[1]))
    }

    /// One column of the strip under the header.
    private enum Stat: Identifiable {
        case rating(Double, count: Int?)
        case chart(position: Int, genre: String)
        case developer(String)
        case size(value: String, unit: String)
        case version(String, when: String?)
        case compatibility(String)

        var id: String {
            switch self {
            case .rating:        return "rating"
            case .chart:         return "chart"
            case .developer:     return "developer"
            case .size:          return "size"
            case .version:       return "version"
            case .compatibility: return "compatibility"
            }
        }
    }

    /// What the strip has to show, in the order the App Store shows it.
    ///
    /// Apple knows nothing about most of a mod repository, and an unresolved
    /// app was left with a single SIZE column floating in the middle of an
    /// otherwise empty row. The repository always declares a version, usually
    /// a minimum iOS and often a publisher, so those fill the strip back out -
    /// but only when it would otherwise look broken rather than sparse, so an
    /// app the lookup *did* resolve keeps exactly the columns it always had.
    private var stats: [Stat] {
        var columns: [Stat] = []

        if let rating = storeMetadata?.averageUserRating {
            columns.append(.rating(rating, count: storeMetadata?.userRatingCount))
        }
        if let position = chartPosition {
            columns.append(.chart(position: position,
                                  genre: storeMetadata?.primaryGenreName ?? ""))
        }
        // The repo's own attribution is skipped when the header subtitle is
        // already showing it: an unresolved app has one name for its
        // publisher, and printing it as the title's subtitle, a stat column
        // and an Information row is the same fact three times.
        if let developer = storeMetadata?.artistName
            ?? app.developerName.flatMap({ subtitleOptions.contains($0) ? nil : $0 }),
           !developer.isEmpty {
            columns.append(.developer(developer))
        }
        if let size = sizeParts {
            columns.append(.size(value: size.value, unit: size.unit))
        }

        guard columns.count < 3 else { return columns }

        if let version {
            columns.append(.version(version.displayVersion,
                                    when: version.date.map(Self.relativeDate)))
        }
        if columns.count < 3, let compatibility {
            columns.append(.compatibility(compatibility))
        }
        return columns
    }

    @ViewBuilder private var statStrip: some View {
        if typeSize.isAccessibilitySize {
            // Side by side, the columns ran into one another at these sizes.
            // One stat per line instead, each as tall as its text.
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(stats.enumerated()), id: \.element.id) { index, stat in
                    if index > 0 { Divider() }
                    column(for: stat)
                }
            }
            .padding(.horizontal, 20)
        } else {
            columnStrip
        }
    }

    private var columnStrip: some View {
        // Not a horizontal ScrollView: with at most four columns everything
        // fits, and equal-width columns spread across the row the way the
        // App Store's do. A ScrollView would left-hug them instead, which
        // looks broken whenever only one or two have data.
        HStack(spacing: 0) {
            ForEach(Array(stats.enumerated()), id: \.element.id) { index, stat in
                if index > 0 { statDivider }
                column(for: stat)
            }
        }
        // The columns each ask for `maxWidth: .infinity`, but a child cannot
        // widen a stack that is sizing itself to its content - so without this
        // the whole strip hugged its columns' intrinsic widths and sat in the
        // left two-thirds of the screen with a wedge of dead space beside it,
        // while still looking internally even.
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func column(for stat: Stat) -> some View {
        switch stat {
        case .rating(let rating, let count):
            statColumn(label: count.map { "\(Self.formattedCount($0)) RATINGS" } ?? "RATING",
                       value: { Text(String(format: "%.1f", rating)).font(statValueFont) },
                       detail: { starRow(for: rating) })

        case .chart(let position, let genre):
            statColumn(label: "CHART",
                       value: { Text("#\(position)").font(statValueFont) },
                       detail: { statDetail(genre) })

        case .developer(let developer):
            statColumn(label: "DEVELOPER",
                       value: {
                           Image(systemName: "person.crop.square")
                               .font(.title3)
                               // Decorative: the developer's name is in the
                               // detail line below, and an unlabelled symbol
                               // is read out by its own name.
                               .accessibilityHidden(true)
                       },
                       detail: { statDetail(developer) })

        case .size(let value, let unit):
            statColumn(label: "SIZE",
                       value: { Text(value).font(statValueFont) },
                       detail: { statDetail(unit) })

        case .version(let number, let when):
            statColumn(label: "VERSION",
                       value: {
                           Text(number)
                               .font(statValueFont)
                               .lineLimit(1)
                               .minimumScaleFactor(0.5)
                       },
                       detail: { statDetail(when ?? "") })

        case .compatibility(let requirement):
            statColumn(label: "REQUIRES",
                       value: {
                           Image(systemName: "iphone")
                               .font(.title3)
                               .accessibilityHidden(true)
                       },
                       detail: { statDetail(requirement) })
        }
    }

    private func statDetail(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lockupLineLimit(1)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.75)
    }

    /// "3 weeks ago" for the version column's second line.
    private static func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// 21pt in the strip, where the columns share a fixed height; scaled with
    /// the text once each stat has a line of its own.
    private var statValueFont: Font {
        typeSize.isAccessibilitySize ? .title2.weight(.semibold)
                                     : .system(size: 21, weight: .semibold)
    }

    @ViewBuilder private func statColumn<Value: View, Detail: View>(
        label: String,
        @ViewBuilder value: () -> Value,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                value()
                    .foregroundStyle(.secondary)
                detail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 0) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                value()
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                detail()
            }
            .frame(maxWidth: .infinity)
            .frame(height: 66)
        }
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: 1, height: 44)
    }

    private func starRow(for rating: Double) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: starSymbol(index: index, rating: rating))
                    // 9pt sat under the 11pt iOS minimum legible size. Symbols
                    // sized with a text style also scale with Dynamic Type.
                    .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
    }

    /// Rounded to the nearest half star, matching the App Store's own listing
    /// - a plain round to the nearest whole star drew a 4.5 identically to a
    /// genuine 5.0, overstating the rating by up to half a star.
    private func starSymbol(index: Int, rating: Double) -> String {
        let position = Double(index) + 1
        let filled = (rating * 2).rounded() / 2
        if position <= filled { return "star.fill" }
        if position - 0.5 <= filled { return "star.leadinghalf.filled" }
        return "star"
    }

    static func formattedCount(_ count: Int) -> String {
        switch count {
        case 0..<1_000:
            return "\(count)"
        case 1_000..<1_000_000:
            // Rounding after formatting let 999,999 / 1000 = 999.999 round up
            // to "1000K" instead of crossing into the million branch below.
            let thousands = (Double(count) / 1_000).rounded()
            return thousands >= 1_000
                ? String(format: "%.1fM", Double(count) / 1_000_000)
                : String(format: "%.0fK", thousands)
        default:
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }

    // MARK: Action details

    /// Whether `actionDetails` has anything to render. Without this it always
    /// occupies a (zero-height) slot in the header stack, and the stack still
    /// pays the spacing on either side of it - visible as an unexplained gap
    /// above the stat strip.
    private var hasActionDetails: Bool {
        if let version, !version.isCompatibleWithCurrentDevice { return true }
        return app.isPatreonGated
    }

    /// Supplementary state the compact header pill can't show: download
    /// progress, compatibility/Patreon notices, and failures.
    @ViewBuilder private var actionDetails: some View {
        if hasActionDetails {
            actionDetailsContent
        }
    }

    private var actionDetailsContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let version, !version.isCompatibleWithCurrentDevice {
                Label(compatibilityMessage(version), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if app.isPatreonGated {
                Text("This app is gated behind Patreon. Rubidium does not sign in to Patreon, "
                   + "so the download will fail unless the link is public.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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
            sectionTitle("About")
            ExpandableText(text: description, moreTitle: "Show more", lessTitle: "Show less")
        }
        .padding(.horizontal, 20)
    }

    /// Whether two blocks of repo prose say the same thing.
    ///
    /// Prefix rather than equality, because the pair that actually turns up is
    /// a release note that opens with the whole description and then adds a
    /// line. Both are clamped to three lines on screen, so what the reader
    /// gets in that case is the same paragraph printed twice under two
    /// headings. The What's New heading still carries the version and the date,
    /// which is the part that was not already said.
    private static func sameText(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = lhs?.trimmingCharacters(in: .whitespacesAndNewlines), !lhs.isEmpty,
              let rhs = rhs?.trimmingCharacters(in: .whitespacesAndNewlines), !rhs.isEmpty
        else { return false }
        return lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }

    private var releaseNotesText: String? {
        let candidates = [storeMetadata?.releaseNotes, version?.localizedDescription]
        return candidates.compactMap { $0 }.first { !$0.isEmpty }
    }

    /// The App Store's own What's New block: a title that pushes the list of
    /// every other build, the version and how long ago it shipped on one line
    /// under it, then Apple's release notes with an inline expander.
    ///
    /// The chevron does *not* lead to Apple's version history - that is not
    /// obtainable. Apple server-renders only the current version's notes, and
    /// the full history its own web client shows comes from an endpoint behind
    /// a rotating token. What it leads to is every build of this app the added
    /// repositories actually carry, which is a different thing and is named
    /// like one.
    private func versionSection(_ current: AltAppVersion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink {
                AvailableBuildsView(bundleIdentifier: app.bundleIdentifier,
                                    title: appMetadata.displayName(for: app))
            } label: {
                HStack(spacing: 4) {
                    sectionTitle("What's New")
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        // The link already announces itself; the chevron is
                        // the visual half of that, not extra information.
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Text("Version \(storeMetadata?.version ?? current.displayVersion)")
                Spacer(minLength: 8)
                if let date = storeMetadata?.currentVersionReleaseDate ?? current.date {
                    // Relative rather than absolute, the way the App Store
                    // writes it: "1mo ago" answers "is this maintained?",
                    // which is the actual question, and "Apr 27, 2026" makes
                    // the reader do the subtraction.
                    Text(date, format: Self.relativeDateStyle)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            // Apple's release notes first, for the same reason the App Store
            // description wins above. Suppressed when it would repeat the
            // About text, which sloppier repos do produce - compared on the
            // trimmed strings, because the pair that actually shows up
            // differs only by a trailing newline.
            if let notes = releaseNotesText, !Self.sameText(notes, descriptionText) {
                ExpandableText(text: notes)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
    }

    private static let relativeDateStyle: Date.RelativeFormatStyle = {
        var style = Date.RelativeFormatStyle()
        style.presentation = .numeric
        style.unitsStyle = .abbreviated
        return style
    }()

    /// Everything the app asks for, as pills.
    ///
    /// One shape for both kinds. A privacy permission and an entitlement are
    /// the same fact to the reader - something this build wants that the stock
    /// app did not - and giving the first a full-width card with a usage
    /// description while the second got a chip made the section look like two
    /// unrelated lists. The usage strings are the source's copy of Apple's,
    /// they run a sentence each, and they pushed the entitlements a screen
    /// down; the permission's name is the part that carries the warning.
    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Permissions")
            WrappingChips(items: permissionChips)
        }
        .padding(.horizontal, 20)
    }

    /// Privacy permissions first - those are what the app will actually ask
    /// the user for - then the entitlements it declares.
    private var permissionChips: [WrappingChips.Item] {
        privacyPermissions.map {
            WrappingChips.Item(text: PrivacyPermission.title(for: $0.key),
                               symbol: PrivacyPermission.symbolName(for: $0.key))
        }
        + permissions.entitlements.map {
            WrappingChips.Item(text: $0, monospaced: true)
        }
    }

    /// Sorted so the ones that say something come first - a source that lists
    /// a permission without a usage description has told the reader nothing,
    /// and those belong under the ones that did.
    private var privacyPermissions: [(key: String, value: String)] {
        permissions.privacy
            .map { (key: $0.key, value: $0.value) }
            .sorted {
                if $0.value.isEmpty != $1.value.isEmpty { return !$0.value.isEmpty }
                return $0.key < $1.key
            }
    }


    // MARK: Modified install

    @ViewBuilder private var modInstallSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Modified Build Available")

            Text("A tweak is known for this app - Rubidium can download it, merge it "
               + "into your own copy, and open it ready to sign.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                installModified()
            } label: {
                if isInstallingModified {
                    HStack(spacing: 6) {
                        ProgressView()
                        Text("Preparing…")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Label("Install Modified \(app.name)", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(isInstallingModified || version == nil)
        }
        .padding(.horizontal, 20)
    }

    private func installModified() {
        guard let version else { return }
        isInstallingModified = true
        modInstallError = nil

        Task { @MainActor in
            defer { isInstallingModified = false }
            do {
                let itemID: UUID
                if let existing = existingDownload {
                    itemID = existing.id
                } else {
                    let state = await downloader.download(app: app,
                                                          version: version,
                                                          sourceName: browseApp.sourceName,
                                                          into: library)
                    switch state {
                    case .finished(let libraryItemID):
                        itemID = libraryItemID
                    case .failed(let message):
                        throw ModInstallError.downloadFailed(message)
                    case .cancelled:
                        return
                    case .downloading:
                        return // AppDownloader.download only returns once terminal.
                    }
                }

                guard let item = library.unsigned.first(where: { $0.id == itemID }) else {
                    throw ModInstallError.downloadFailed(
                        "The download finished but its file could not be found.")
                }

                let installer = TweakInstaller(catalog: tweakCatalog, library: tweaks)
                let resolution = try await installer.resolveDylibs(
                    forBundleIdentifier: app.bundleIdentifier,
                    appVersion: version.version)

                pendingModifiedSign = ModifiedSignRequest(item: item, tweakIDs: resolution.tweakIDs)
            } catch {
                modInstallError = error.localizedDescription
            }
        }
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Information")
            VStack(spacing: 6) {
                DetailRow(label: "Identifier", value: app.bundleIdentifier)
                // Real App Store genre when resolved; the repo's own
                // `category` field is empty on most repos in practice.
                if let category = storeMetadata?.primaryGenreName ?? app.category {
                    DetailRow(label: "Category", value: category.capitalized)
                }
                // The source's own attribution first: a modded build is
                // published by whoever packaged it, not by the App Store
                // seller whose name the lookup returns.
                if let developer = app.developerName ?? storeMetadata?.sellerName {
                    DetailRow(label: "Developer", value: developer)
                }
                if let compatibility {
                    DetailRow(label: "Compatibility", value: compatibility)
                }
                DetailRow(label: "Source", value: browseApp.sourceName)
                // Only where it says something. "Total Builds: 1" is the
                // absence of a version history dressed up as a statistic.
                if app.versions.count > 1 {
                    DetailRow(label: "Total Builds", value: "\(app.versions.count)")
                }
                if let size = displaySize {
                    DetailRow(label: "Size", value: size)
                }
                if let versionRange {
                    DetailRow(label: "Version", value: versionRange)
                }
            }
            .font(.callout)

        }
        .padding(.horizontal, 20)
    }

    /// The requirement of the build Get would actually install, rather than
    /// the lowest floor anywhere in the listing - the question being answered
    /// is "will this run on my phone", not "did it ever run on an old one".
    private var compatibility: String? {
        guard let minimum = app.latestCompatibleVersion?.minOSVersion
                ?? storeMetadata?.minimumOSVersion
        else { return nil }
        return "iOS \(minimum)+"
    }

    /// Oldest to newest across this listing only. A bundle identifier spans
    /// several sources with different histories, but every other row here -
    /// Source, Size, Developer - describes this one listing, and a range that
    /// silently widened to include other sources would not match them.
    private var versionRange: String? {
        // AltStore's rule: `versions` is newest-first, so the tail is oldest.
        guard let newest = app.versions.first else { return nil }
        guard let oldest = app.versions.last, oldest.id != newest.id else {
            return readableVersion(newest)
        }
        return "\(oldest.displayVersion)\u{2013}\(newest.displayVersion)"
    }

    /// A repo that puts a build number in `version` ("629100") would show a
    /// number that means nothing, a few lines under What's New saying
    /// "6.25.000" for the same app. When the App Store's own version is known
    /// and the listing's has no dots in it, lead with the App Store's and keep
    /// the build in brackets.
    private func readableVersion(_ build: AltAppVersion) -> String {
        let shown = build.displayVersion
        if let store = storeMetadata?.version, !shown.contains("."), store != shown {
            return "\(store) (\(shown))"
        }
        return shown
    }

    private var displaySize: String? {
        if let version, version.size > 0 { return version.formattedSize }
        if let bytes = storeMetadata?.fileSizeBytes, bytes > 0 {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return nil
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline)
    }

    // MARK: Actions

    /// Straight download when there is nothing to choose (a single build in a
    /// single repository); otherwise opens the repository/mod/version picker,
    /// which seeds itself from this screen's own listing.
    private func beginGet() {
        // Dumb Mode: this page is one listing, so Get takes that listing.
        guard !preferences.isDumbMode else {
            download()
            return
        }

        let builds = sources.builds(forBundleIdentifier: app.bundleIdentifier)
        let total = builds.reduce(0) { $0 + max($1.app.versions.count, 1) }
        guard total > 1 else {
            download()
            return
        }
        isPickingVariant = true
    }

    /// Once this listing is in the Library, the button's next step is signing
    /// it, not downloading it again.
    private func getOrSign() {
        if let existing = existingDownload {
            pendingModifiedSign = ModifiedSignRequest(item: existing, tweakIDs: [])
        } else {
            beginGet()
        }
    }

    private func download() {
        guard let version else { return }
        download(app: app, version: version, sourceName: browseApp.sourceName)
    }

    private func download(app: AltApp, version: AltAppVersion, sourceName: String) {
        Task { @MainActor in
            let state = await downloader.download(app: app,
                                                  version: version,
                                                  sourceName: sourceName,
                                                  into: library)
            if case .failed(let message) = state {
                errorMessage = message
            }
        }
    }
}

private extension Array {
    /// The cycling subtitle indexes into a list whose length changes as App
    /// Store metadata resolves, so an index that was valid a moment ago can
    /// briefly point past the end.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
