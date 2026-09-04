//
//  AppDetailView.swift
//  Crucible
//

import SwiftUI

struct AppDetailView: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var tweakCatalog: TweakCatalogStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var appMetadata: AppCategoryStore
    @EnvironmentObject private var sources: SourceStore
    @Environment(\.openURL) private var openURL

    @State private var selectedVersion: AltAppVersion?
    @State private var subtitleIndex = 0
    @State private var isPickingVariant = false
    @State private var pickerRepoName = ""
    @State private var pickerModName = ""

    /// Drives the header subtitle alternating between the App Store developer
    /// and the category, the way the App Store's own header cycles metadata.
    private let subtitleTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    @State private var isDescriptionExpanded = false
    @State private var isWhatsNewExpanded = false
    @State private var pendingSign: LibraryItem?
    @State private var errorMessage: String?

    @State private var idttsReport: IDTTSReport?
    @State private var isScanningIDTTS = false
    @State private var idttsError: String?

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
    /// alone would put a Sign button on this page over some other curator's
    /// file, and hide the Get button that is the only way to actually fetch
    /// this one.
    ///
    /// Within the listing it still prefers an exact version match but falls
    /// back to any build of it: the repository's declared version and the IPA's
    /// real CFBundleShortVersionString often disagree, and offering a redundant
    /// re-download because of that is worse than being slightly imprecise.
    private var existingDownload: LibraryItem? {
        let candidates = library.unsignedOriginals(forListing: app.name,
                                                   sourceName: browseApp.sourceName,
                                                   bundleIdentifier: app.bundleIdentifier)
        return candidates.first { $0.version == version?.version } ?? candidates.first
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
                        actionDetails
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 22)

                    if hasStatStrip {
                        statStrip
                    }
                }

                if tweakCatalog.hasTweaks(forBundleIdentifier: app.bundleIdentifier) {
                    modInstallSection
                }

                // idttsSection hidden temporarily during the App Store layout pass.

                if !previewScreenshots.isEmpty {
                    ScreenshotCarousel(screenshots: previewScreenshots)
                }

                if let description = descriptionText { descriptionSection(description) }

                if let version { versionSection(version) }

                if !app.permissions.isEmpty { permissionsSection }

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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Ink rather than accent, to sit alongside the back chevron
                // as a peer rather than reading as the page's main action.
                ShareLink(item: shareText)
                    .tint(.primary)
            }
        }
        .sheet(item: $pendingSign) { item in
            PrepareSignSheet(item: item)
        }
        .sheet(isPresented: $isPickingVariant) {
            VariantPickerSheet(groups: groupedBuilds,
                                selectedRepoName: $pickerRepoName,
                                selectedModName: $pickerModName,
                                selectedVersion: $selectedVersion,
                                onGet: { download(variant: pickedVariant) })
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
        if options.isEmpty, let subtitle = app.subtitle { options.append(subtitle) }
        return options
    }

    /// Apple's own copy wins here: a repo's description is very often a wall
    /// of curator notes and emoji rather than a description of the app.
    private var descriptionText: String? {
        let candidates = [storeMetadata?.storeDescription, app.localizedDescription]
        return candidates.compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Repo-declared screenshots when present, otherwise the App Store's own
    /// - most repos either omit screenshots entirely or link stale ones.
    private var previewScreenshots: [Screenshot] {
        let declared = app.screenshots.forCurrentDevice()
        if !declared.isEmpty { return declared }
        return (storeMetadata?.screenshotURLs ?? []).map {
            Screenshot(url: $0, width: nil, height: nil)
        }
    }

    // MARK: Header

    /// Icon on the left, and a right column that stacks title, subtitle, then
    /// the action pill - the App Store puts the button *under* the subtitle
    /// inside that column, not opposite the icon.
    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            RemoteAppIconView(url: appMetadata.iconURL(for: app), size: 110)

            VStack(alignment: .leading, spacing: 0) {
                Text(appMetadata.displayName(for: app))
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle = subtitleOptions[safe: subtitleIndex] {
                    Text(subtitle)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                        .id(subtitle)
                        .transition(.opacity)
                }

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    headerTrailingControl

                    if app.isPatreonGated {
                        Text("Patreon\nOnly")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(height: 110, alignment: .topLeading)
        }
    }

    @ViewBuilder private var headerTrailingControl: some View {
        if let job = activeJob, job.state == .downloading {
            ProgressView(value: job.fraction)
                .frame(width: 68)
        } else if let existing = existingDownload {
            storeButton(title: "Sign", enabled: !certificates.certificates.isEmpty) {
                pendingSign = existing
            }
        } else {
            storeButton(title: "Get", enabled: version != nil) {
                beginGet()
            }
        }
    }

    /// The App Store's pill shape, in Rubidium's own accent rather than
    /// Apple's blue: this is the page's one primary action and it should read
    /// as this app's, not as a transplanted App Store control. Disabled fades
    /// to gray rather than losing the shape.
    private func storeButton(title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 74, height: 32)
                .background(Capsule().fill(enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.gray)))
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
    private var hasStatStrip: Bool {
        storeMetadata?.averageUserRating != nil
            || chartPosition != nil
            || storeMetadata?.artistName != nil
            || sizeParts != nil
    }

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

    private var statStrip: some View {
        // Not a horizontal ScrollView: with at most three columns everything
        // fits, and equal-width columns spread across the row the way the
        // App Store's do. A ScrollView would left-hug them instead, which
        // looks broken whenever only one or two have data.
        HStack(spacing: 0) {
                if let rating = storeMetadata?.averageUserRating {
                    statColumn(
                        label: storeMetadata?.userRatingCount
                            .map { "\(Self.formattedCount($0)) RATINGS" } ?? "RATING",
                        value: { Text(String(format: "%.1f", rating)).font(statValueFont) },
                        detail: { starRow(for: rating) })
                }

                if let position = chartPosition {
                    if storeMetadata?.averageUserRating != nil { statDivider }
                    statColumn(
                        label: "CHART",
                        value: { Text("#\(position)").font(statValueFont) },
                        detail: {
                            Text(storeMetadata?.primaryGenreName ?? "")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        })
                }

                if let developer = storeMetadata?.artistName {
                    if storeMetadata?.averageUserRating != nil || chartPosition != nil {
                        statDivider
                    }
                    statColumn(
                        label: "DEVELOPER",
                        value: {
                            Image(systemName: "person.crop.square")
                                .font(.system(size: 19, weight: .regular))
                        },
                        detail: {
                            Text(developer)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        })
                }

                if let size = sizeParts {
                    if storeMetadata?.averageUserRating != nil
                        || chartPosition != nil
                        || storeMetadata?.artistName != nil {
                        statDivider
                    }
                    statColumn(
                        label: "SIZE",
                        value: { Text(size.value).font(statValueFont) },
                        detail: {
                            Text(size.unit)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        })
                }
        }
        // The columns each ask for `maxWidth: .infinity`, but a child cannot
        // widen a stack that is sizing itself to its content - so without this
        // the whole strip hugged its columns' intrinsic widths and sat in the
        // left two-thirds of the screen with a wedge of dead space beside it,
        // while still looking internally even.
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    private var statValueFont: Font { .system(size: 21, weight: .semibold) }

    private func statColumn<Value: View, Detail: View>(
        label: String,
        @ViewBuilder value: () -> Value,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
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

    private var statDivider: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: 1, height: 44)
    }

    private func starRow(for rating: Double) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: starSymbol(index: index, rating: rating))
                    .font(.system(size: 9))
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

    private static func formattedCount(_ count: Int) -> String {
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
        if let job = activeJob, job.state == .downloading { return true }
        if let job = activeJob, case .failed = job.state { return true }
        if existingDownload != nil { return true }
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
            if let job = activeJob, job.state == .downloading {
                HStack {
                    Text(job.progressDescription).font(.caption)
                    Spacer()
                    Button("Cancel") { downloader.cancel(job) }
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            } else if existingDownload != nil {
                Text(certificates.certificates.isEmpty
                     ? "Import a certificate in Settings before signing."
                     : "Already in your Library as an unsigned original.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let version, !version.isCompatibleWithCurrentDevice {
                Label(compatibilityMessage(version), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if app.isPatreonGated {
                Text("This app is gated behind Patreon. Crucible does not sign in to Patreon, "
                   + "so the download will fail unless the link is public.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let job = activeJob, case .failed(let message) = job.state {
                Label(message, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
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
            Text(description)
                .font(.subheadline)
                .lineLimit(isDescriptionExpanded ? nil : 6)
                .fixedSize(horizontal: false, vertical: true)

            if description.count > 280 {
                Button(isDescriptionExpanded ? "Show less" : "Show more") {
                    withAnimation { isDescriptionExpanded.toggle() }
                }
                .font(.caption.weight(.medium))
            }
        }
        .padding(.horizontal, 16)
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
            // description wins above. Suppressed only when it would repeat
            // the About text verbatim, which sloppier repos do produce.
            if let notes = releaseNotesText, notes != descriptionText {
                Text(notes)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(isWhatsNewExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)

                if notes.count > 180 {
                    HStack {
                        Spacer()
                        Button(isWhatsNewExpanded ? "less" : "more") {
                            withAnimation { isWhatsNewExpanded.toggle() }
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private static let relativeDateStyle: Date.RelativeFormatStyle = {
        var style = Date.RelativeFormatStyle()
        style.presentation = .numeric
        style.unitsStyle = .abbreviated
        return style
    }()

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Permissions")

            if !app.permissions.entitlements.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(app.permissions.entitlements, id: \.self) { entitlement in
                        Text(entitlement)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Entitlements the app declares. Crucible replaces these with your "
                   + "provisioning profile's entitlements when signing, so any the profile "
                   + "does not grant will stop working.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }

            if !app.permissions.privacy.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(app.permissions.privacy.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(key).font(.caption.weight(.medium))
                            if !value.isEmpty {
                                Text(value)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: Modified install

    @ViewBuilder private var modInstallSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Modified Build Available")

            Text("A tweak is known for this app - Crucible can download it, merge it "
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
        .padding(.horizontal, 16)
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
                    case .downloading:
                        return // AppDownloader.download only returns once finished/failed.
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

    // MARK: IDTTS

    @ViewBuilder private var idttsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("IDTTS Scan")
                Spacer()
                if let idttsReport {
                    let flagged = idttsReport.suspiciousDylibCount + idttsReport.suspiciousEntitlementKeys.count
                    Label(idttsReport.isClean ? "Clean" : "\(flagged) flagged",
                          systemImage: idttsReport.isClean ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(idttsReport.isClean ? .green : .orange)
                }
            }

            if let report = idttsReport {
                idttsReportView(report)
            } else {
                Text("I Don't Trust This Shit - scans the actual binary for injected "
                   + "dylibs and sensitive entitlements before you run it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    runIDTTSScan()
                } label: {
                    if isScanningIDTTS {
                        HStack(spacing: 6) {
                            ProgressView()
                            Text("Scanning…")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Label("Scan with IDTTS", systemImage: "shield.lefthalf.filled")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isScanningIDTTS || existingDownload == nil)

                if existingDownload == nil {
                    Text("Download the app first, then scan it before signing.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if let idttsError {
                    Text(idttsError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func idttsReportView(_ report: IDTTSReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !report.dylibs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Linked libraries (\(report.dylibs.count))")
                        .font(.caption.weight(.semibold))
                    ForEach(report.dylibs) { entry in
                        HStack(spacing: 6) {
                            Image(systemName: entry.isSuspicious
                                  ? "exclamationmark.triangle.fill" : "checkmark.circle")
                                .font(.caption2)
                                .foregroundStyle(entry.isSuspicious ? .orange : .secondary)
                            Text(entry.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(entry.isSuspicious ? .primary : .secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
            }

            if !report.suspiciousEntitlementKeys.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sensitive entitlements")
                        .font(.caption.weight(.semibold))
                    ForEach(report.suspiciousEntitlementKeys, id: \.self) { key in
                        Text(key)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.orange)
                    }
                }
            }

            Text(report.hasCodeSignature
                 ? "\(report.entitlementKeys.count) entitlement\(report.entitlementKeys.count == 1 ? "" : "s") declared."
                 : "No embedded code signature found to read entitlements from.")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            Button("Scan again") {
                idttsReport = nil
                idttsError = nil
            }
            .font(.caption.weight(.medium))
        }
    }

    private func runIDTTSScan() {
        guard let existing = existingDownload else { return }
        isScanningIDTTS = true
        idttsError = nil
        Task { @MainActor in
            defer { isScanningIDTTS = false }
            do {
                idttsReport = try await IDTTSScanner.scanIPA(at: existing.fileURL)
            } catch {
                idttsError = error.localizedDescription
            }
        }
    }

    // MARK: All versions

    /// One row per (repository, distinct mod name) - `aggregatedApps`
    /// collapses this bundle identifier down to a single browse-list entry,
    /// but that entry is routinely one of dozens of separately-curated mods
    /// sharing the same bundle ID, each with their own version history. This
    /// is where that collapse gets undone: every real variant, grouped by
    /// the repository that carries it.
    private var groupedBuilds: [(repoName: String, variants: [BrowseApp])] {
        let allBuilds = sources.builds(forBundleIdentifier: app.bundleIdentifier)

        // The same (repo, mod name) pair can appear more than once in a
        // repo's own feed (re-listed, re-published); keep whichever copy
        // carries the fuller version history rather than showing duplicates.
        var bestByKey: [String: BrowseApp] = [:]
        for build in allBuilds {
            let key = "\(build.sourceID)\u{0}\(build.app.name)"
            if let existing = bestByKey[key] {
                if build.app.versions.count > existing.app.versions.count {
                    bestByKey[key] = build
                }
            } else {
                bestByKey[key] = build
            }
        }

        let byRepo = Dictionary(grouping: bestByKey.values, by: { $0.sourceName })
        return byRepo
            .map { repoName, variants in
                (repoName: repoName,
                 variants: variants.sorted {
                     $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
                 })
            }
            .sorted { $0.repoName.localizedCaseInsensitiveCompare($1.repoName) == .orderedAscending }
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Information")
            VStack(spacing: 6) {
                DetailRow(label: "Bundle ID", value: app.bundleIdentifier, monospaced: true)
                // Real App Store genre when resolved; the repo's own
                // `category` field is empty on most repos in practice.
                if let category = storeMetadata?.primaryGenreName ?? app.category {
                    DetailRow(label: "Category", value: category.capitalized)
                }
                if let seller = storeMetadata?.sellerName {
                    DetailRow(label: "Seller", value: seller)
                }
                if let size = displaySize {
                    DetailRow(label: "Size", value: size)
                }
                if let minimum = version?.minOSVersion ?? storeMetadata?.minimumOSVersion {
                    DetailRow(label: "Requires", value: "iOS \(minimum)")
                }
                if let ageRating = storeMetadata?.contentAdvisoryRating {
                    DetailRow(label: "Age Rating", value: ageRating)
                }
                DetailRow(label: "Repository", value: browseApp.sourceName)
                if let storeURL = storeMetadata?.trackViewURL {
                    Link(destination: storeURL) {
                        DetailRow(label: "App Store", value: "View Listing")
                    }
                }
            }
            .font(.callout)

            if !(storeMetadata?.advisories.isEmpty ?? true) {
                Text(storeMetadata?.advisories.joined(separator: " · ") ?? "")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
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

    /// Straight download when there's nothing to choose (a single mod in a
    /// single repo); otherwise opens the repository/modification/version
    /// picker seeded with this screen's own build so "Get" defaults to
    /// exactly what's on screen.
    private func beginGet() {
        let groups = groupedBuilds
        let totalVariants = groups.reduce(0) { $0 + $1.variants.count }
        guard totalVariants > 1 else {
            download()
            return
        }
        pickerRepoName = browseApp.sourceName
        pickerModName = app.name
        // Without this the sheet opens with its Version row showing "-" and
        // the Get pill disabled - the row handlers inside the picker seed
        // this themselves once touched, but nothing seeded it for the state
        // the sheet actually opens in.
        selectedVersion = version ?? app.latestCompatibleVersion ?? app.versions.first
        isPickingVariant = true
    }

    /// The (repo, mod) pair the picker sheet currently has selected, resolved
    /// back to its BrowseApp so the download call can reach its bundle and
    /// source name.
    private var pickedVariant: BrowseApp? {
        groupedBuilds
            .first { $0.repoName == pickerRepoName }?
            .variants.first { $0.app.name == pickerModName }
    }

    private func download() {
        guard let version else { return }
        download(app: app, version: version, sourceName: browseApp.sourceName)
    }

    private func download(variant: BrowseApp?) {
        guard let variant, let version = selectedVersion ?? variant.app.latestCompatibleVersion else { return }
        download(app: variant.app, version: version, sourceName: variant.sourceName)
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
