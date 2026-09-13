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

    @State private var selectedCertificate: StoredCertificate?
    @State private var bundleIdentifier: String = ""
    @State private var displayName: String = ""
    @State private var options = SigningOptions.default
    @State private var startSigning = false
    @State private var pickingIcon = false
    @State private var installJob: InstallJob?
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

                if let warning = compatibilityWarning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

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
                    options.replacementIconPath = urls.first?.path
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
        NavigationLink(destination: destination()) {
            HStack {
                Text(label)
                Spacer(minLength: 8)
                Text(value.isEmpty ? placeholder : value)
                    .font(monospaced ? .callout.monospaced() : .body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
                SigningCertificatePicker(selection: $selectedCertificate,
                                         onSelect: prefillBundleIdentifier)
            } label: {
                HStack {
                    Text("Certificate")
                    Spacer(minLength: 8)
                    Text(selectedCertificate?.name ?? "No Certificate")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                HStack {
                    Text("Properties")
                    Spacer(minLength: 8)
                    Text(optionsSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                                      isEnabled: selectedCertificate != nil,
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
        options.installAfterSigning && !options.dryRun && tls.isConfigured
    }

    private func start() {
        guard selectedCertificate != nil else { return }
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

        Task { @MainActor in
            installJob = await installer.signAndInstall(item: item,
                                                        certificate: certificate,
                                                        options: resolvedOptions,
                                                        sourceName: item.sourceName,
                                                        context: context)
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

    /// Warns when the chosen bundle ID is not covered by the profile - the
    /// single most common reason a technically-successful sign still will not
    /// install.
    private var compatibilityWarning: String? {
        guard let certificate = selectedCertificate,
              !bundleIdentifier.isEmpty else { return nil }

        // The rule itself lives with the budget, so this screen and the queue
        // cannot disagree about what a profile covers - and so that this one
        // also accounts for randomisation, which it used to ignore.
        return certificate.coverageProblem(for: bundleIdentifier,
                                           randomised: options.randomizeBundleIdentifier)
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

    /// Starts from the app's own identifier, and only moves it when moving it
    /// keeps the app intact.
    ///
    /// An identifier is not a formality. Extensions, app groups, keychain
    /// access groups, URL schemes and iCloud containers are all named after it,
    /// and rewriting the app's own identifier drags every one of them along -
    /// so the thing that installs is no longer quite the app that was
    /// downloaded. Doing that silently, to make one profile fit, is worse than
    /// saying the profile does not fit.
    ///
    /// So: a prefix profile can host the app under its own leaf name, which
    /// costs nothing and lets several apps coexist. An exact App ID cannot host
    /// anything but itself, and the honest answer there is a warning, not a
    /// rewrite - `compatibilityWarning` says so, and the field stays editable
    /// for anyone who does want to overwrite the identity on purpose.
    private func prefillBundleIdentifier() {
        let original = item.bundleIdentifier ?? ""
        bundleIdentifier = original

        guard let pattern = selectedCertificate?.bundleIdentifierPattern,
              pattern.hasSuffix(".*"),
              !original.hasPrefix(String(pattern.dropLast(1))) else { return }

        // Only for a prefix profile, and only when the app is not already
        // inside it: keep the app's own last component so the result still
        // reads as that app rather than as a slot.
        let prefix = String(pattern.dropLast(1))
        let leaf = original.split(separator: ".").last.map(String.init) ?? "app"
        bundleIdentifier = prefix + leaf
    }
}
