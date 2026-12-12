//
//  PrepareSignSheet.swift
//  Rubidium
//
//  Confirms what will be signed, with what, before starting.
//
//  Bundle ID is front and centre because it is the thing most likely to stop an
//  install - a profile that does not cover the app's identifier produces a
//  signature that succeeds and an install that is refused with no explanation.
//
//  It is shown, not silently changed. The identifier is the app's identity:
//  extensions, app groups, keychain access groups, URL schemes and iCloud
//  containers are all named after it, so rewriting it rewrites all of them and
//  what installs is no longer quite the app that was downloaded. This sheet
//  keeps the app's own identifier and warns when the profile cannot carry it.
//  The field stays editable for anyone who means to overwrite it.
//

import SwiftUI

struct PrepareSignSheet: View {

    let item: LibraryItem
    /// Tweak ids already imported (e.g. by the catalog auto-merge pipeline)
    /// that should start enabled, on top of whatever the user's own per-app
    /// or global defaults already select.
    var presetTweakIDs: [UUID] = []

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var optionsStore: SigningOptionsStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var selectedCertificate: StoredCertificate?
    @State private var bundleIdentifier: String = ""
    @State private var displayName: String = ""
    @State private var options = SigningOptions.default
    @State private var startSigning = false
    @State private var pickingIcon = false
    @State private var installJob: InstallJob?
    /// A sign-and-install run is in flight. Stops a second tap from starting
    /// another run before the install sheet has covered the form.
    @State private var isStarting = false
    /// Whether `prefill` has already run.
    ///
    /// It used to key off `selectedCertificate == nil`, which is only a proxy
    /// for "first appearance" when a default certificate exists. With none
    /// imported the guard never closed, so every return from a pushed screen -
    /// the injector, all options - re-ran prefill and threw away everything
    /// the user had just chosen.
    @State private var hasPrefilled = false

    var body: some View {
        NavStack {
            Form {
                customizationSection
                signingSection
                advancedSection

                // Room for the button that floats over the form, so the last
                // row can still be reached and read.
                Color.clear
                    .frame(height: 30)
                    .listRowBackground(Color.clear)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { iconTitle }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset", action: reset)
                }
            }
            .overlay(alignment: .bottom) { startButton }
            .onAppear(perform: prefill)
            .sheet(isPresented: $pickingIcon) {
                DocumentPicker(contentTypes: [.png, .image],
                               tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                    guard let url = urls.first else { return }
                    options.replacementIconPath = storeReplacementIcon(url)
                }
            }
            .fullScreenCover(isPresented: $startSigning) {
                if let certificate = selectedCertificate {
                    SignSheet(item: item,
                              certificate: certificate,
                              options: resolvedOptions)
                }
            }
            .fullScreenCover(item: $installJob) { job in
                InstallSheet(job: job)
            }
        }
    }

    /// The app itself as the title, rather than its name spelled out: the
    /// sheet is already about one app and the name is on the row below.
    private var iconTitle: some View {
        Group {
            if let image = UIImage(contentsOfFile: item.iconURL.path) {
                Image(uiImage: image).resizable()
            } else {
                RoundedRectangle(cornerRadius: 38 * 0.225, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 38 * 0.225, style: .continuous))
    }

    // MARK: Sections

    private var customizationSection: some View {
        Section {
            Menu {
                Button {
                    pickingIcon = true
                } label: {
                    Label("Choose from Files", systemImage: "folder")
                }
                if options.replacementIconPath != nil {
                    Button(role: .destructive) {
                        options.replacementIconPath = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            } label: {
                // The artwork is the control: a Menu tints a text label with
                // the accent, and a red "App Icon" row read as a warning.
                replacementIcon
            }

            field("Name", value: displayName, placeholder: item.displayName) {
                SigningFieldEditor(title: "Name",
                                   placeholder: item.displayName,
                                   text: $displayName)
            }

            field("Identifier",
                  value: bundleIdentifier,
                  placeholder: item.bundleIdentifier ?? "the original identifier",
                  monospaced: true) {
                SigningFieldEditor(title: "Identifier",
                                   placeholder: item.bundleIdentifier ?? "the original identifier",
                                   monospaced: true,
                                   text: $bundleIdentifier)
            }

            field("Version",
                  value: options.bundleVersion ?? "",
                  placeholder: item.version ?? "the original version") {
                SigningFieldEditor(title: "Version",
                                   placeholder: item.version ?? "the original version",
                                   text: Binding(get: { options.bundleVersion ?? "" },
                                                 set: { options.bundleVersion = $0.isEmpty ? nil : $0 }))
            }
        } header: {
            SectionHeaderLabel(title: "Customization")
        }
    }

    /// A row that shows what a field is set to and pushes its editor.
    private func field<Destination: View>(_ label: String,
                                          value: String,
                                          placeholder: String,
                                          monospaced: Bool = false,
                                          @ViewBuilder destination: () -> Destination) -> some View {
        let shown = value.isEmpty ? placeholder : value
        return NavigationLink(destination: destination()) {
            if typeSize.isAccessibilitySize {
                // Stacked: side by side the value was cut to "La…er" and the
                // label broke mid-word.
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                    Group {
                        if monospaced {
                            Text(identifier: shown)
                        } else {
                            Text(shown)
                        }
                    }
                    .font(monospaced ? .callout.monospaced() : .body)
                    .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                HStack {
                    Text(label)
                    Spacer(minLength: 8)
                    Text(shown)
                        .font(monospaced ? .callout.monospaced() : .body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    @ViewBuilder private var replacementIcon: some View {
        Group {
            if let path = options.replacementIconPath,
               let image = UIImage(contentsOfFile: path) {
                Image(uiImage: image).resizable()
            } else if let image = UIImage(contentsOfFile: item.iconURL.path) {
                Image(uiImage: image).resizable()
            } else {
                RoundedRectangle(cornerRadius: 56 * 0.225, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 56 * 0.225, style: .continuous))
    }

    private var signingSection: some View {
        Section {
            NavigationLink {
                SigningCertificatePicker(selection: $selectedCertificate)
            } label: {
                ValueRowLabel(title: "Certificate") {
                    Text(selectedCertificate?.name ?? "No Certificate")
                        .foregroundStyle(.secondary)
                        .lockupLineLimit(1)
                        .truncationMode(.middle)
                }
            }
        } header: {
            SectionHeaderLabel(title: "Signing")
        }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Modify") {
                NavigationLink("Existing Dylibs") {
                    SigningDylibsView(ipa: item.fileURL, options: $options)
                }
                NavigationLink("Frameworks & PlugIns") {
                    SigningFrameworksView(ipa: item.fileURL, options: $options)
                }
                NavigationLink("Entitlements") {
                    SigningEntitlementsScreen(customPath: $options.customEntitlementsPath)
                }
                NavigationLink("Tweaks") {
                    InjectorView(bundleIdentifier: item.bundleIdentifier,
                                 appName: item.displayName,
                                 appVersion: item.version,
                                 options: $options)
                }
            }

            NavigationLink {
                AppSigningOptionsView(bundleIdentifier: item.bundleIdentifier,
                                      appName: item.displayName,
                                      appVersion: item.version,
                                      options: $options)
            } label: {
                ValueRowLabel(title: "Properties") {
                    Text(optionsSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lockupLineLimit(1)
                }
            }
        } header: {
            SectionHeaderLabel(title: "Advanced")
        }
    }

    /// The one action, floating over the form rather than hiding in the
    /// navigation bar - it is the reason the sheet exists.
    private var startButton: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            FadingBlur()
                .overlay(alignment: .bottom) {
                    SheetActionButton(title: "Start Signing",
                                      isEnabled: selectedCertificate != nil && !isStarting,
                                      action: start)
                        .padding(.horizontal, 16)
                        .offset(y: -40)
                }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    /// Puts every choice back to what opening the sheet would have produced.
    private func reset() {
        hasPrefilled = false
        prefill()
    }

    // MARK: Actions

    private var willInstall: Bool {
        options.installAfterSigning && !options.dryRun && tls.isReadyToInstall
    }

    private func start() {
        guard selectedCertificate != nil, !isStarting else { return }
        beginWork()
    }

    private func beginWork() {
        guard let certificate = selectedCertificate else { return }

        guard willInstall else {
            startSigning = true
            return
        }

        let context = InstallContext(tls: tls,
                                     certificates: certificates,
                                     library: library,
                                     installed: installed,
                                     tweaks: tweaks)

        isStarting = true
        Task { @MainActor in
            defer { isStarting = false }
            // The sheet opens as soon as the job exists, so the signing
            // stages are visible instead of a greyed-out button for the whole
            // run. It is not set again at the end: someone who hid the sheet
            // while it signed should not have it reopen on them.
            await installer.signAndInstall(item: item,
                                           certificate: certificate,
                                           options: resolvedOptions,
                                           sourceName: item.sourceName,
                                           context: context) { job in
                installJob = job
            }
        }
    }

    /// The picker hands back a temporary copy that the system may clear, but
    /// the path is saved with "Remember for this app" and reused by later
    /// re-signs. Keep a copy in app storage and use that instead.
    private func storeReplacementIcon(_ url: URL) -> String {
        let fm = FileManager.default
        let directory = Paths.options.appendingPathComponent("Icons", isDirectory: true)
        let destination = directory.appendingPathComponent("\(UUID().uuidString).png")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            try fm.copyItem(at: url, to: destination)
            return destination.path
        } catch {
            return url.path
        }
    }

    // MARK: Derived

    private var optionsSummary: String {
        let active = options.activeSummary
        guard !active.isEmpty else { return "Default" }
        return active.count <= 2
            ? active.joined(separator: ", ")
            : "\(active[0]) +\(active.count - 1)"
    }

    private var resolvedOptions: SigningOptions {
        var resolved = options
        resolved.bundleIdentifier = bundleIdentifier.isEmpty ? nil : bundleIdentifier
        resolved.displayName = displayName.isEmpty ? nil : displayName
        return resolved
    }

    // MARK: Prefill

    private func prefill() {
        guard !hasPrefilled else { return }
        hasPrefilled = true
        selectedCertificate = certificates.defaultCertificate
        // Per-app settings if this app has them, global defaults otherwise.
        options = optionsStore.options(forBundleIdentifier: item.bundleIdentifier)
        // Seeded from what just loaded, the same way `bundleIdentifier` is
        // below - not reset to "". `resolvedOptions` always writes this
        // field's current value back into `options.displayName`, so leaving
        // it blank here silently discarded a saved name on every sign, even
        // though the editor still showed it as set.
        displayName = options.displayName ?? ""
        for id in presetTweakIDs where !options.injectedTweakIDs.contains(id) {
            options.injectedTweakIDs.append(id)
        }
        prefillBundleIdentifier()
    }

    /// Shows the app's own identifier, and leaves it alone.
    ///
    /// An identifier is not a formality. Extensions, app groups, keychain
    /// access groups, URL schemes and iCloud containers are all named after it,
    /// and rewriting the app's own identifier drags every one of them along -
    /// so the thing that installs is no longer quite the app that was
    /// downloaded.
    ///
    /// There is no reason to. The profile's App ID does not have to match what
    /// is being signed: the signature carries the profile's
    /// `application-identifier` and the bundle keeps its own
    /// `CFBundleIdentifier`, iOS installs it, and an exact-App-ID profile
    /// signs a whole library this way. An earlier version rewrote the
    /// identifier to make the two agree, which fixed nothing and broke the
    /// apps it touched. The field stays editable for anyone who wants a second
    /// copy alongside the original.
    private func prefillBundleIdentifier() {
        bundleIdentifier = item.bundleIdentifier ?? ""
    }
}
