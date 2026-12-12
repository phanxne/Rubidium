//
//  InstalledTab.swift
//  Rubidium
//
//  Rubidium's record of what it installed.
//
//  iOS gives third-party apps no way to enumerate installed applications, so
//  this is a log of handoffs, not a verified inventory. The UI states that
//  rather than implying certainty it does not have.
//

import SwiftUI

struct InstalledTab: View {

    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var deviceApps: DeviceAppsStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var categories: AppCategoryStore
    @EnvironmentObject private var queue: InstallQueue
    @EnvironmentObject private var expiry: ExpiryNotifier

    @EnvironmentObject private var router: TabRouter
    @State private var activeJob: InstallJob?
    @State private var addingRepository = false
    @State private var searchText = ""
    @State private var showingRollover = false
    @State private var showingQueue = false

    /// Recomputed on appear and whenever either side of the comparison moves,
    /// rather than per body pass: finding updates means walking the whole
    /// catalogue, which can be 15,000 rows.
    @State private var updates: [AvailableUpdate] = []

    @State private var updateError: String?
    /// Certificate the queue should sign the current run with: the one the
    /// app was installed with, so a single update needs no questions.
    @State private var queueCertificateID: UUID?
    @State private var autoStartQueue = false

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()
                content
            }
            .navigationTitle("Installed")
            .toolbar { rolloverButton }
            .background(rolloverLink)
            .background(queueLink)
            .sheet(item: $activeJob) { job in
                InstallSheet(job: job)
            }
            .alert("Update failed",
                   isPresented: Binding(get: { updateError != nil },
                                        set: { if !$0 { updateError = nil } })) {
                Button("OK", role: .cancel) { updateError = nil }
            } message: {
                Text(updateError ?? "")
            }
        }
        .onAppear {
            refreshUpdates()
            deviceApps.refresh(reconciling: installed, candidates: catalogIdentifiers)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { deviceApps.refresh(reconciling: installed, candidates: catalogIdentifiers) }
        }
        // Hopped rather than run inline: `@Published` fires on `willSet`, so
        // `installed.apps`/`sources.apps` still hold the *previous* array
        // inside this closure, and `refreshUpdates` reads them directly - the
        // same trap documented on RootTabView's own subscriptions.
        .onReceive(installed.$apps) { _ in
            Task { @MainActor in refreshUpdates() }
        }
        .onReceive(sources.$apps) { _ in
            Task { @MainActor in refreshUpdates() }
        }
    }

    /// The batch re-sign, reached from here rather than from the expiry
    /// banner: the banner is about one certificate, this is about every app
    /// that certificate signed.
    @ToolbarContentBuilder private var rolloverButton: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if !installed.apps.isEmpty {
                Button {
                    showingRollover = true
                } label: {
                    Label("Re-sign apps", systemImage: "arrow.triangle.2.circlepath")
                }
                .tint(installed.appsNeedingResign(certificates: certificates.certificates).isEmpty
                      ? .primary : .orange)
            }
        }
    }

    /// `navigationDestination` is iOS 16; this is its iOS 15 equivalent.
    private var rolloverLink: some View {
        NavigationLink(isActive: $showingRollover) {
            CertificateRolloverView()
        } label: {
            EmptyView()
        }
        .opacity(0)
    }

    private var filteredApps: [InstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return installed.apps }
        return installed.apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
            || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    /// One button, to whatever comes next: what is already in Library before
    /// anything that needs downloading.
    @ViewBuilder private var emptyStateAction: some View {
        switch GetStarted.installedNextStep(libraryCount: library.unsigned.count + library.signed.count,
                                            repositoryCount: sources.sources.count) {
        case .library:
            Button("Open Library") { router.selected = .library }
                .buttonStyle(.borderedProminent)
        case .discover:
            Button("Find Apps") { router.selected = .discover }
                .buttonStyle(.borderedProminent)
        case .addRepository:
            Button("Add a Repository") { addingRepository = true }
                .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var content: some View {
        if installed.apps.isEmpty && deviceApps.sideloaded.isEmpty {
            EmptyStateView(icon: "iphone",
                           title: "Nothing installed yet",
                           message: "Get an app in Discover, then install it from Library. It shows up "
                                  + "here so it can be re-signed before the certificate expires.") {
                emptyStateAction
            }
            .sheet(isPresented: $addingRepository) { AddSourceSheet() }
        } else if filteredApps.isEmpty && !searchText.isEmpty
                    && !deviceApps.sideloaded.contains(where: {
                        $0.name.localizedCaseInsensitiveContains(searchText)
                            || $0.bundleIdentifier.localizedCaseInsensitiveContains(searchText) }) {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search Installed")
        } else {
            List {
                let needingResign = installed.appsNeedingResign(
                    certificates: certificates.certificates).filter { app in
                    filteredApps.contains { $0.id == app.id }
                }

                let visibleUpdates = updates.filter { update in
                    filteredApps.contains { $0.id == update.installed.id }
                }

                if !visibleUpdates.isEmpty {
                    Section {
                        ForEach(visibleUpdates) { update in
                            updateRow(update)
                        }
                    } header: {
                        HStack {
                            Text("Updates available")
                            Spacer()
                            if visibleUpdates.count > 1 {
                                Button("Update All") { beginUpdateAll(visibleUpdates) }
                                    .font(.caption.weight(.semibold))
                                    .textCase(nil)
                                    .disabled(isUpdating || queue.isRunning)
                            }
                        }
                    } footer: {
                        Text("A newer build is listed by the repository this was installed from. "
                           + "Updating one re-opens the signing sheet for it. Update All runs "
                           + "them through the queue instead: the certificate is chosen once, "
                           + "then every download and every signature happens on its own, and "
                           + "the only thing left per app is the install prompt iOS puts on "
                           + "your home screen.")
                    }
                }

                if !needingResign.isEmpty {
                    Section {
                        ForEach(needingResign) { app in
                            row(for: app)
                        }
                    } header: {
                        // One above the other at the accessibility sizes,
                        // where side by side split both into hyphenated
                        // fragments.
                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Needs re-signing")
                                resignDeadline(for: needingResign)
                            }
                        } else {
                            HStack {
                                Text("Needs re-signing")
                                Spacer()
                                resignDeadline(for: needingResign)
                            }
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("These were signed with a certificate that has expired or is "
                               + "close to it. Re-sign them before it lapses, or they stop "
                               + "launching.")
                            reminderControl
                        }
                    }
                }

                // Only when Rubidium installed something: other sideloaded
                // apps alone left an empty "Installed" heading above them.
                let installedHere = filteredApps.filter { app in
                    !needingResign.contains(where: { $0.id == app.id })
                }
                if !installedHere.isEmpty || deviceApps.sideloaded.isEmpty {
                Section {
                    ForEach(installedHere) { app in
                        row(for: app)
                    }
                } header: {
                    Text("Installed")
                } footer: {
                    if deviceApps.status == .available {
                        Text("Checked against the apps actually on this device.")
                    } else {
                        Text("iOS did not let Rubidium read the list of installed apps, so this "
                           + "is what Rubidium handed to the installer. An app is marked "
                           + "unconfirmed until iOS has read its payload; this list drifts "
                           + "if you delete an app.")
                    }
                }
                }

                let others = deviceApps.sideloaded.filter { app in
                    searchText.isEmpty
                        || app.name.localizedCaseInsensitiveContains(searchText)
                        || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
                }
                if !others.isEmpty {
                    Section {
                        ForEach(others) { app in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.body.weight(.medium)).lockupLineLimit(1)
                                Text(identifier: app.bundleIdentifier)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lockupLineLimit(1)
                                    .truncationMode(.middle)
                                if let version = app.version {
                                    Text("v\(version)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("Other sideloaded apps")
                    } footer: {
                        Text("Signed with a developer certificate, but not installed by Rubidium.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search Installed")
        }
    }

    private func row(for app: InstalledApp) -> some View {
        NavigationLink {
            InstalledAppDetailView(app: app, activeJob: $activeJob)
        } label: {
            InstalledRow(app: app,
                         certificate: certificates.certificates.first { $0.id == app.certificateID },
                         hasOriginal: hasOriginal(app),
                         iconURL: iconURL(for: app))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                installed.forget(app)
            } label: {
                Label("Forget", systemImage: "eye.slash")
            }
        }
    }

    // MARK: Expiry

    /// The deadline itself, not just that there is one. "Needs re-signing" is
    /// a state; "stops working Friday" is something a person can plan around.
    @ViewBuilder private func resignDeadline(for apps: [InstalledApp]) -> some View {
        if let deadline = soonestDeadline(among: apps) {
            Text(deadlineLabel(for: deadline))
                .textCase(nil)
                .foregroundStyle(deadline > Date() ? .orange : .red)
        }
    }

    /// When the first of these apps stops launching.
    private func soonestDeadline(among apps: [InstalledApp]) -> Date? {
        let ids = Set(apps.compactMap(\.certificateID))
        return certificates.certificates
            .filter { ids.contains($0.id) }
            .compactMap(\.expirationDate)
            .min()
    }

    private func deadlineLabel(for date: Date) -> String {
        guard date > Date() else { return "Expired" }
        let hours = Int(date.timeIntervalSinceNow / 3600)
        if hours < 24 { return hours <= 1 ? "Stops working within the hour"
                                          : "Stops working in \(hours)h" }
        let days = hours / 24
        return "Stops working in \(days)d"
    }

    /// Offers the reminder, or says why there is not one.
    ///
    /// Deliberately behind a tap rather than asked for at launch: a permission
    /// prompt before the user has installed anything is one they decline, and
    /// iOS only asks once.
    @ViewBuilder private var reminderControl: some View {
        switch expiry.permission {
        case .notAsked:
            Button("Remind Me Before They Expire") {
                Task {
                    guard await expiry.requestPermission() else { return }
                    await expiry.reschedule(certificates: certificates.certificates,
                                            apps: installed.apps)
                }
            }
            .font(.footnote.weight(.semibold))

        case .granted:
            Label(expiry.scheduledCount > 0
                  ? "Reminders on - two days and twelve hours before"
                  : "Reminders on - nothing left to remind you about",
                  systemImage: "bell.badge")
                .font(.footnote)

        case .denied:
            Text("Notifications are off for Rubidium, so nothing will warn you while the app "
               + "is closed. Turn them on in iOS Settings.")
                .font(.footnote)
        }
    }

    // MARK: Updates

    private func updateRow(_ update: AvailableUpdate) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                AppDetailView(browseApp: update.build)
            } label: {
                // The name as installed, not the App Store's: this tab lists
                // what is on the device, and one bundle identifier can be a
                // dozen differently-named mods.
                UpdateAppRowContent(update: update, title: update.installed.displayName)
            }
            .buttonStyle(.plain)

            UpdateActionButton(state: updateState(for: update)) {
                beginUpdate(update)
            }
        }
    }

    private func updateState(for update: AvailableUpdate) -> UpdateActionButton.State {
        let bundleIdentifier = update.build.app.bundleIdentifier
        if let job = downloader.job(forListing: update.build.app.name,
                                    sourceName: update.build.sourceName,
                                    bundleIdentifier: bundleIdentifier),
           job.state == .downloading {
            return .downloading(job.fraction)
        }
        if queue.isRunning, queue.entries.contains(where: { $0.bundleIdentifier == bundleIdentifier }) {
            return .preparing
        }
        return .idle
    }

    private var isUpdating: Bool { queue.isRunning }

    /// Hands every pending update to the install queue.
    ///
    /// This used to walk the list one at a time, opening a full signing sheet
    /// for each - which meant a twelve-app update was twelve certificate
    /// pickers answered identically, and any one of them dismissed by accident
    /// silently abandoned the rest of the batch.
    ///
    /// The queue asks for the certificate once. Downloading and signing then
    /// need nobody, which is the slow nine tenths of the work. What genuinely
    /// cannot be batched is the last step: `itms-services://` hands each app
    /// to the system installer, and the user has to confirm that prompt on
    /// their home screen. So this is not unattended - it is one decision plus
    /// N confirmations instead of N decisions plus N confirmations.
    private func beginUpdateAll(_ pending: [AvailableUpdate]) {
        guard !pending.isEmpty else { return }
        queue.replace(with: pending.map { update in
            QueuedInstall(displayName: update.installed.displayName,
                          bundleIdentifier: update.installed.bundleIdentifier,
                          origin: .update(update.installed, update.build, update.newVersion))
        })
        queueCertificateID = nil
        autoStartQueue = false
        showingQueue = true
    }

    /// `navigationDestination` is iOS 16; this is its iOS 15 equivalent.
    private var queueLink: some View {
        NavigationLink(isActive: $showingQueue) {
            InstallQueueView(autoStart: autoStartQueue, preferredCertificateID: queueCertificateID)
        } label: {
            EmptyView()
        }
        .opacity(0)
    }

    /// Every bundle identifier the sources know, for the per-app lookups the
    /// device scan falls back to.
    private var catalogIdentifiers: [String] {
        sources.apps.map(\.app.bundleIdentifier)
    }

    private func refreshUpdates() {
        // The full list, not `aggregatedApps()`: that one keeps a single build
        // per bundle identifier, which for an app carried as dozens of mods
        // throws away every listing except the newest - including, almost
        // always, the one actually installed.
        // The repository's own name for each install's listing, which is the
        // only thing that tells one mod of an app from another - see
        // `UpdateChecker.narrow`. It lives on the Library item the install was
        // built from, so it is resolved here rather than stored twice.
        let listingNames = Dictionary(
            (library.unsigned + library.signed).compactMap { item in
                item.sourceAppName.map { (item.id, $0) }
            },
            uniquingKeysWith: { first, _ in first })

        updates = UpdateChecker.updates(installed: installed.apps,
                                        catalog: sources.apps,
                                        listingNames: listingNames)
    }

    /// Updates one app without asking anything.
    ///
    /// It runs through the same queue as "Update All": download the newer
    /// build, sign it with the certificate the app was installed with and its
    /// saved options, keep the bundle identifier so iOS replaces the app, then
    /// hand it to the system installer. If that certificate is gone or
    /// expired, the queue opens with its picker instead of guessing.
    private func beginUpdate(_ update: AvailableUpdate) {
        guard !queue.isRunning else { return }
        queue.replace(with: [QueuedInstall(displayName: update.installed.displayName,
                                           bundleIdentifier: update.installed.bundleIdentifier,
                                           origin: .update(update.installed, update.build, update.newVersion))])
        queueCertificateID = Self.usableCertificate(for: update.installed,
                                                    in: certificates.certificates)?.id
        autoStartQueue = queueCertificateID != nil && tls.isReadyToInstall
        showingQueue = true
    }

    /// The certificate an app was installed with, if it can still sign.
    static func usableCertificate(for app: InstalledApp,
                                  in certificates: [StoredCertificate]) -> StoredCertificate? {
        let candidate = certificates.first { $0.id == app.certificateID }
            ?? certificates.first { $0.isDefault }
        guard let candidate, !candidate.status.isCritical else { return nil }
        return candidate
    }

    private func hasOriginal(_ app: InstalledApp) -> Bool {
        guard let id = app.libraryItemID, let item = library.item(id: id) else { return false }
        return item.fileExists
    }

    /// An icon carries no identity the way a name does - see
    /// `AppCategoryStore.iconURL(for:)` - so matching just on
    /// (repository, bundle identifier) is safe even though it isn't
    /// precise enough to prove which listing was actually installed: at
    /// worst a sibling mod's icon shows before the row is even opened, not
    /// a wrong install or update.
    private func iconURL(for app: InstalledApp) -> URL? {
        guard let sourceName = app.sourceName else { return nil }
        guard let match = sources.builds(forBundleIdentifier: app.bundleIdentifier)
            .first(where: { $0.sourceName == sourceName }) else { return nil }
        return categories.iconURL(for: match.app)
    }
}

// MARK: - Row

private struct InstalledRow: View {
    let app: InstalledApp
    let certificate: StoredCertificate?
    let hasOriginal: Bool
    var iconURL: URL?

    var body: some View {
        AdaptiveLockup(spacing: 12) {
            RemoteAppIconView(url: iconURL, size: 40)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.body.weight(.medium))
                    .lockupLineLimit(1)

                Text(identifier: app.bundleIdentifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lockupLineLimit(1)
                    .truncationMode(.middle)

                details
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lockupLineLimit(1)
            }
        } accessory: {
            if let certificate {
                ExpiryBadge(status: certificate.status)
            }
        }
        .padding(.vertical, 3)
    }

    /// Version, install date and any caveats, as one run of text so it wraps
    /// as a sentence would at the accessibility sizes. Separate views in a row
    /// were each squeezed to an ellipsis there.
    private var details: Text {
        var parts: [Text] = []
        if let version = app.version { parts.append(Text("v\(version)")) }
        parts.append(Text(app.installedAt.formatted(date: .abbreviated, time: .omitted)))
        if !hasOriginal {
            parts.append(Text("no original").foregroundColor(.orange))
        }
        // Said plainly rather than left to the list's footer: this row is
        // what Rubidium handed to iOS, and nothing has corroborated that it
        // arrived.
        if !app.isConfirmed {
            parts.append(Text("unconfirmed"))
        }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(" · ") + $1 }
    }
}

// MARK: - Detail

struct InstalledAppDetailView: View {

    let app: InstalledApp
    @Binding var activeJob: InstallJob?

    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var optionsStore: SigningOptionsStore
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var categories: AppCategoryStore
    @EnvironmentObject private var queue: InstallQueue
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCertificateID: UUID?
    @State private var options = SigningOptions.default
    @State private var isResigning = false

    /// The build the user picked in "Other builds", held while its
    /// consequences are confirmed.
    @State private var pendingSwitch: BrowseApp?
    @State private var switchingTo: String?
    @State private var pendingSwitchSign: LibraryItem?
    @State private var switchError: String?

    private var original: LibraryItem? {
        guard let id = app.libraryItemID else { return nil }
        return library.item(id: id)
    }

    private var selectedCertificate: StoredCertificate? {
        certificates.certificates.first { $0.id == selectedCertificateID }
            ?? certificates.defaultCertificate
    }

    private var canResign: Bool {
        original?.fileExists == true && selectedCertificate != nil && tls.isReadyToInstall
    }

    var body: some View {
        List {
            Section("Application") {
                DetailRow(label: "Bundle ID", value: app.bundleIdentifier, monospaced: true)
                if let version = app.version {
                    DetailRow(label: "Version", value: version)
                }
                DetailRow(label: "Installed",
                          value: app.installedAt.formatted(date: .abbreviated, time: .shortened))
                if let source = app.sourceName {
                    DetailRow(label: "Source", value: source)
                }
            }

            modsSection

            otherBuildsSection

            resignSection

            Section {
                Button(role: .destructive) {
                    installed.forget(app)
                    dismiss()
                } label: {
                    Label("Forget this app", systemImage: "eye.slash")
                }
            } footer: {
                Text("Removes it from this list only. The app stays on your home screen.")
            }
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            selectedCertificateID = app.certificateID ?? certificates.defaultCertificate?.id
            options = optionsStore.options(forBundleIdentifier: app.bundleIdentifier)
        }
        // A confirmation rather than a plain tap: switching mods can cost the
        // app's data, and which way it goes depends on the certificate, so the
        // consequence is spelled out before anything is downloaded.
        .alert("Switch to \(pendingSwitch?.app.name ?? "this build")?",
               isPresented: Binding(get: { pendingSwitch != nil },
                                    set: { if !$0 { pendingSwitch = nil } })) {
            Button("Cancel", role: .cancel) { pendingSwitch = nil }
            Button(switchKeepsData ? "Switch" : "Switch anyway",
                   role: switchKeepsData ? nil : .destructive) {
                if let build = pendingSwitch { beginSwitch(to: build) }
                pendingSwitch = nil
            }
        } message: {
            Text(switchWarning)
        }
        .sheet(item: $pendingSwitchSign) { item in
            PrepareSignSheet(item: item)
        }
        .alert("Switch failed",
               isPresented: Binding(get: { switchError != nil },
                                    set: { if !$0 { switchError = nil } })) {
            Button("OK", role: .cancel) { switchError = nil }
        } message: {
            Text(switchError ?? "")
        }
    }

    // MARK: Other builds

    /// Every other listing of this bundle identifier: the same app as packaged
    /// by a different curator, with different tweaks injected.
    ///
    /// This is a deliberate, user-driven swap, which is why it is offered here
    /// and never by the update checker - that one refuses to cross mods,
    /// because doing it silently would replace someone's build with a
    /// stranger's.
    private var otherBuilds: [BrowseApp] {
        let others = sources.builds(forBundleIdentifier: app.bundleIdentifier)
            .filter { $0.app.name != app.displayName || $0.sourceName != app.sourceName }

        // A repository lists the same mod once per release, so the raw list is
        // mostly the same handful of names repeated at descending versions.
        // Collapsing to the newest of each (name, repository) turns that back
        // into what the user is actually choosing between: distinct mods.
        var newest: [String: BrowseApp] = [:]
        for build in others {
            let key = "\(build.sourceID)\u{0}\(build.app.name)"
            guard let existing = newest[key] else {
                newest[key] = build
                continue
            }
            let candidate = build.app.latestVersion?.version ?? ""
            let incumbent = existing.app.latestVersion?.version ?? ""
            if candidate.compare(incumbent, options: .numeric) == .orderedDescending {
                newest[key] = build
            }
        }

        return newest.values.sorted {
            $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
    }

    /// Whether switching would keep the app's data.
    ///
    /// iOS replaces an app in place - keeping its data container - only when
    /// the replacement carries the same bundle identifier *and* the same
    /// signing identity. A different certificate makes iOS refuse the install
    /// outright until the old copy is deleted, which takes the data with it.
    /// Randomising the identifier sidesteps the whole question by making the
    /// result a separate app.
    private var switchKeepsData: Bool {
        guard !options.randomizeBundleIdentifier else { return false }
        guard let installedCertificate = app.certificateID else { return false }
        return selectedCertificate?.id == installedCertificate
    }

    private var switchWarning: String {
        if options.randomizeBundleIdentifier {
            return "\"Randomize bundle ID\" is on for this app, so the new build installs "
                 + "alongside the current one as a separate app rather than replacing it."
        }
        if app.certificateID == nil {
            return "Rubidium does not know which certificate the installed copy was signed "
                 + "with, so it cannot tell whether iOS will accept the replacement. If the "
                 + "install fails, delete the app first - that also deletes its data."
        }
        if !switchKeepsData {
            return "This would be signed with a different certificate than the installed copy, "
                 + "so iOS will refuse to replace it. You would have to delete the app first, "
                 + "which deletes its data."
        }
        return "Same bundle identifier and same certificate, so iOS replaces the app in place "
             + "and its data is kept. Mods store data differently, though - a build that reads "
             + "the old data differently can still leave the app confused."
    }

    @ViewBuilder private var otherBuildsSection: some View {
        let others = otherBuilds
        if !others.isEmpty {
            Section {
                ForEach(others.prefix(20)) { build in
                    Button {
                        pendingSwitch = build
                    } label: {
                        HStack(spacing: 12) {
                            RemoteAppIconView(url: categories.iconURL(for: build.app), size: 40)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(build.app.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.primary)
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    if let version = build.app.latestVersion {
                                        Text(version.displayVersion)
                                    }
                                    Text("· \(build.sourceName)").lineLimit(1)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 0)

                            if switchingTo == build.id.uuidString {
                                ProgressView()
                            }
                        }
                    }
                    // Without this the button tints its whole label - name,
                    // version and repository all come out in the accent
                    // colour, which reads as a link rather than a row.
                    .buttonStyle(.plain)
                    .disabled(switchingTo != nil)
                }
            } header: {
                Text("Other builds")
            } footer: {
                Text("Other mods of this same app, from every repository. Switching downloads "
                   + "the chosen build and re-opens the signing sheet."
                   + (switchKeepsData ? "" : " Read the warning before switching - "
                                            + "this one cannot keep the app's data."))
            }
        }
    }

    private func beginSwitch(to build: BrowseApp) {
        // No silent fallback to `latestVersion` when nothing fits this
        // device: `UpdateChecker` already refuses this exact case ("an
        // update it cannot install is not an update"), and switching replaces
        // the installed app in place, so downloading one anyway would cost a
        // download, a re-sign and a reinstall for a build that cannot run -
        // and take the working copy with it.
        guard let version = build.app.versions.first(where: \.isCompatibleWithCurrentDevice) else {
            switchError = "No version of \(build.app.name) is marked compatible with this device."
            return
        }

        switchingTo = build.id.uuidString
        Task { @MainActor in
            defer { switchingTo = nil }

            let state = await downloader.download(app: build.app,
                                                  version: version,
                                                  sourceName: build.sourceName,
                                                  into: library)
            switch state {
            case .finished(let libraryItemID):
                guard let item = library.unsigned.first(where: { $0.id == libraryItemID }) else {
                    switchError = "The download finished but its file could not be found."
                    return
                }
                pendingSwitchSign = item
            case .failed(let message):
                switchError = message
            case .cancelled:
                break
            case .downloading:
                break // download(…) only returns once terminal.
            }
        }
    }

    // MARK: Mods

    /// Toggling a tweak here is the "mod manager" - it can't avoid a re-sign
    /// the way a jailbroken runtime toggle would (iOS won't launch a modified,
    /// unsigned bundle), so instead it makes the re-sign automatic and fast:
    /// flip the switch, the app comes back re-signed and reinstalled with the
    /// same certificate a few seconds later.
    @ViewBuilder private var modsSection: some View {
        if !tweaks.tweaks.isEmpty {
            Section {
                ForEach(tweaks.tweaks) { tweak in
                    Toggle(isOn: tweakBinding(tweak.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tweak.name)
                            if !tweak.isPresent {
                                Text("Missing from disk")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .disabled(isResigning || !tweak.isPresent)
                }
            } header: {
                Text("Mods")
            } footer: {
                Text(canResign
                     ? "Toggling a mod re-signs and reinstalls the app automatically."
                     : "Changes are saved, but need the original IPA, a certificate, "
                     + "and the install server before they take effect.")
            }
        }
    }

    private func tweakBinding(_ tweakID: UUID) -> Binding<Bool> {
        Binding(
            get: { options.injectedTweakIDs.contains(tweakID) },
            set: { isOn in
                if isOn {
                    if !options.injectedTweakIDs.contains(tweakID) {
                        options.injectedTweakIDs.append(tweakID)
                    }
                } else {
                    options.injectedTweakIDs.removeAll { $0 == tweakID }
                }
                optionsStore.setOverride(options, forBundleIdentifier: app.bundleIdentifier)
                if canResign { resign() }
            }
        )
    }

    @ViewBuilder private var resignSection: some View {
        Section {
            if original == nil || original?.fileExists == false {
                Label("The original IPA is no longer in the Library.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if certificates.certificates.isEmpty {
                Text("Import a certificate to re-sign.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Certificate", selection: Binding(
                    get: { selectedCertificate?.id },
                    set: { selectedCertificateID = $0 }
                )) {
                    ForEach(certificates.certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }

                Button {
                    resign()
                } label: {
                    if isResigning {
                        HStack(spacing: 6) {
                            ProgressView()
                            Text("Re-signing…")
                        }
                    } else {
                        Label("Re-sign & reinstall", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(isResigning || !canResign)

                if !tls.isReadyToInstall {
                    Text("Set up the install server in Settings › Installation first.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Re-sign")
        } footer: {
            Text("Re-signs the retained original and reinstalls over the existing app. "
               + "The bundle identifier is kept the same so iOS updates it in place "
               + "rather than installing a second copy.")
        }
    }

    private func resign() {
        guard let certificate = selectedCertificate, !isResigning else { return }

        let context = InstallContext(tls: tls,
                                     certificates: certificates,
                                     library: library,
                                     installed: installed,
                                     tweaks: tweaks)

        isResigning = true
        Task { @MainActor in
            defer { isResigning = false }
            let job = await installer.resign(app,
                                             certificate: certificate,
                                             options: options,
                                             context: context)
            activeJob = job
        }
    }
}
