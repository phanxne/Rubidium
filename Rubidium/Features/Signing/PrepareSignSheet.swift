//
//  PrepareSignSheet.swift
//  Rubidium
//
//  Confirms what will be signed, with what, before starting.
//
//  Bundle ID is front and centre because it is the thing that actually has to
//  change: an imported IPA's identifier almost never matches the App ID in the
//  user's provisioning profile, and a mismatch is a guaranteed failure.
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
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCertificate: StoredCertificate?
    @State private var bundleIdentifier: String = ""
    @State private var displayName: String = ""
    @State private var options = SigningOptions.default
    @State private var startSigning = false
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
                certificateSection
                identitySection
                injectorSection
                quickOptionsSection

                if let warning = compatibilityWarning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Sign \(item.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(primaryActionTitle) { start() }
                        .disabled(selectedCertificate == nil)
                        .font(.body.weight(.semibold))
                }
            }
            .onAppear(perform: prefill)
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

    // MARK: Sections

    @ViewBuilder private var certificateSection: some View {
        Section("Certificate") {
            if certificates.certificates.isEmpty {
                Text("No certificates imported. Add one in Settings.")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            } else {
                Picker("Sign with", selection: Binding(
                    get: { selectedCertificate?.id },
                    set: { id in
                        selectedCertificate = certificates.certificates.first { $0.id == id }
                        prefillBundleIdentifier()
                    }
                )) {
                    ForEach(certificates.certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }

                if let certificate = selectedCertificate {
                    HStack {
                        Text("Expires")
                            .foregroundStyle(.secondary)
                        Spacer()
                        ExpiryBadge(status: certificate.status)
                    }
                    if let pattern = certificate.bundleIdentifierPattern {
                        DetailRow(label: "Profile covers", value: pattern, monospaced: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private var identitySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Bundle identifier", text: $bundleIdentifier)
                    .font(.callout.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if let original = item.bundleIdentifier, original != bundleIdentifier {
                    Text("Original: \(original)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Display name", text: $displayName)
        } header: {
            Text("Identity")
        } footer: {
            Text("The bundle identifier must be covered by the selected profile, "
               + "or iOS will refuse to install the signed app.")
        }
    }

    /// Top level, not inside "All options".
    ///
    /// Injecting a tweak is the point of signing an app for most of the people
    /// doing it, and it used to sit four taps deep behind a row labelled "All
    /// options" - past appearance, capabilities, removals, hygiene, deployment
    /// target and entitlements.
    private var injectorSection: some View {
        Section {
            NavigationLink {
                InjectorView(bundleIdentifier: item.bundleIdentifier,
                             appName: item.displayName,
                             appVersion: item.version,
                             options: $options)
            } label: {
                HStack {
                    Label("Injector", systemImage: "syringe")
                    Spacer()
                    Text(injectorSummary)
                        .font(.caption)
                        .foregroundStyle(injectorCount > 0 ? AnyShapeStyle(.tint)
                                                           : AnyShapeStyle(.secondary))
                }
            }
        } footer: {
            Text(injectorCount > 0
                 ? "Linked into the app during signing, in the order listed."
                 : "Add a tweak to link into \(item.displayName) while it is signed.")
        }
    }

    private var injectorCount: Int { options.injectedTweakIDs.count }

    private var injectorSummary: String {
        guard injectorCount > 0 else {
            return options.replaceSubstrateWithElleKit ? "ElleKit only" : "Nothing"
        }
        return "\(injectorCount) tweak\(injectorCount == 1 ? "" : "s")"
    }

    @ViewBuilder private var quickOptionsSection: some View {
        Section {
            Toggle("Randomize bundle ID", isOn: $options.randomizeBundleIdentifier)
            Toggle("Enable file sharing", isOn: $options.enableFileSharing)
            Toggle("Remove app extensions", isOn: $options.removeAppExtensions)
            Toggle("Dry run", isOn: $options.dryRun)

            NavigationLink {
                AppSigningOptionsView(bundleIdentifier: item.bundleIdentifier,
                                      appName: item.displayName,
                                      appVersion: item.version,
                                      options: $options)
            } label: {
                HStack {
                    Text("All options")
                    Spacer()
                    Text(optionsSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } header: {
            HStack {
                Text("Options")
                if optionsStore.hasOverride(forBundleIdentifier: item.bundleIdentifier) {
                    Spacer()
                    Text("Saved for this app")
                        .font(.caption2)
                        .textCase(nil)
                        .foregroundStyle(.tint)
                }
            }
        } footer: {
            Text(options.dryRun
                 ? "A dry run applies every option and reports what it found, but produces no signed app."
                 : "Randomizing lets the same app be installed more than once, and avoids colliding "
                 + "with an App Store listing that shares its identifier.")
        }

        Section {
            Toggle("Install after signing", isOn: $options.installAfterSigning)
                .disabled(options.dryRun || !tls.isConfigured)

            if options.installAfterSigning && !options.dryRun && tls.isConfigured {
                Toggle("Delete signed IPA after installing",
                       isOn: $options.deleteSignedAfterInstall)
            }
        } footer: {
            if !tls.isConfigured {
                Text("Set up the install server in Settings › Installation to install directly. "
                   + "Without it, signing still works and the result can be exported.")
            } else if options.dryRun {
                Text("A dry run produces nothing to install.")
            } else {
                Text("Hands the signed app to iOS over a local HTTPS server. "
                   + "The original is always kept for re-signing.")
            }
        }
    }

    // MARK: Actions

    private var willInstall: Bool {
        options.installAfterSigning && !options.dryRun && tls.isConfigured
    }

    private var primaryActionTitle: String {
        willInstall ? "Sign & Install" : "Sign"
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
              let pattern = certificate.bundleIdentifierPattern,
              !bundleIdentifier.isEmpty else { return nil }

        if pattern == "*" { return nil }
        if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(1))
            return bundleIdentifier.hasPrefix(prefix)
                ? nil
                : "\(bundleIdentifier) is outside the profile's \(pattern) range."
        }
        return pattern == bundleIdentifier
            ? nil
            : "The profile only covers \(pattern). Signing will succeed but the app will not install."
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

    /// Suggests a bundle ID that the selected profile actually covers.
    private func prefillBundleIdentifier() {
        let original = item.bundleIdentifier ?? ""

        guard let pattern = selectedCertificate?.bundleIdentifierPattern else {
            bundleIdentifier = original
            return
        }

        if pattern == "*" {
            // Wildcard profile: the original identifier is already covered.
            bundleIdentifier = original
        } else if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(1))
            if original.hasPrefix(prefix) {
                bundleIdentifier = original
            } else {
                let leaf = original.split(separator: ".").last.map(String.init) ?? "app"
                bundleIdentifier = prefix + leaf
            }
        } else {
            // Explicit App ID: it is the only identifier that will install.
            bundleIdentifier = pattern
        }
    }
}
