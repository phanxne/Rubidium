//
//  SigningOptionsEditor.swift
//  Rubidium
//
//  The full set of signing options, in one reusable form.
//
//  The same editor backs three things - the global defaults, a named preset,
//  and a per-app override - because they are the same type and there is no
//  reason for three screens to drift apart.
//
//  Options are grouped by what they do to the app rather than by how they are
//  implemented. The zsign-flag versus Info.plist-edit distinction matters a
//  great deal inside the pipeline and not at all to someone deciding whether
//  they want file sharing on.
//

import SwiftUI

struct SigningOptionsEditor: View {

    @Binding var options: SigningOptions

    /// Identity is edited in the sign sheet itself, where it sits next to the
    /// certificate that constrains it. Hidden here to avoid two sources of truth.
    var showsIdentity = true
    /// Flow control is per-run, not part of a saved preset.
    var showsFlowControl = true

    @EnvironmentObject private var tweaks: TweakStore

    var body: some View {
        Group {
            if showsIdentity { identitySection }
            appearanceSection
            capabilitiesSection
            removalSection
            hygieneSection
            deploymentSection
            EntitlementsSection(customPath: $options.customEntitlementsPath)
            tweaksSection
            plistSection
            mechanicsSection
            if showsFlowControl { flowSection }
        }
    }

    // MARK: - Identity

    private var identitySection: some View {
        Section {
            LabeledField("Bundle ID", placeholder: "Keep original",
                         text: optionalBinding(\.bundleIdentifier), monospaced: true)
            LabeledField("Name", placeholder: "Keep original",
                         text: optionalBinding(\.displayName))
            LabeledField("Version", placeholder: "Keep original",
                         text: optionalBinding(\.bundleVersion))

            Toggle("Randomize bundle ID", isOn: $options.randomizeBundleIdentifier)
            if options.randomizeBundleIdentifier {
                Toggle("Randomize display name too", isOn: $options.randomizeDisplayName)
            }
        } header: {
            Text("Identity")
        } footer: {
            Text("Randomizing appends the same short token to both, so the same app can be "
               + "installed twice and told apart on the home screen. It also avoids Apple's "
               + "PPQ check flagging an identifier that collides with an App Store listing.")
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            Picker("Force appearance", selection: Binding(
                get: { options.forcedInterfaceStyle },
                set: { options.forcedInterfaceStyle = $0 }
            )) {
                Text("App's own").tag(SigningOptions.InterfaceStyle?.none)
                ForEach(SigningOptions.InterfaceStyle.allCases, id: \.self) { style in
                    Text(style.rawValue).tag(SigningOptions.InterfaceStyle?.some(style))
                }
            }

            Toggle("ProMotion", isOn: $options.enableProMotion)
            Toggle("Game Mode", isOn: $options.enableGameMode)
            Toggle("iPad fullscreen", isOn: $options.enableIPadFullscreen)
            Toggle("Liquid Glass", isOn: $options.enableLiquidGlass)
        } header: {
            Text("Appearance")
        } footer: {
            Text("ProMotion unlocks frame rates above 60Hz on displays that support it. "
               + "iPad fullscreen disables Split View and Slide Over.\n\n"
               + "Liquid Glass only removes the app's opt-out. An app not built against the "
               + "iOS 26 SDK has no opt-out to remove and will not change.")
        }
    }

    // MARK: - Capabilities

    private var capabilitiesSection: some View {
        Section {
            Toggle("File sharing", isOn: $options.enableFileSharing)
        } header: {
            Text("Capabilities")
        } footer: {
            Text("Exposes the app's Documents folder in the Files app, and lets iTunes and "
               + "Finder see it. Useful for apps that hide their own data.")
        }
    }

    // MARK: - Removal

    private var removalSection: some View {
        Section {
            Toggle("URL schemes", isOn: $options.removeURLSchemes)
            Toggle("App extensions", isOn: $options.removeAppExtensions)
            Toggle("Watch app", isOn: $options.removeWatchApp)
            Toggle("Device allow-list", isOn: $options.removeSupportedDevices)
            Toggle("Required capabilities", isOn: $options.removeDeviceCapabilities)
            Toggle("App Transport Security", isOn: $options.removeATSRestrictions)
            Toggle("Provisioning profile", isOn: $options.removeProvisioningProfile)
        } header: {
            Text("Remove")
        } footer: {
            Text("Extensions and watch apps each need their own App ID, so removing them is "
               + "often the difference between an app that installs and one that does not.\n\n"
               + "Removing the provisioning profile after signing is only useful on a "
               + "jailbroken device; on a stock one the app will refuse to launch.")
        }
    }

    // MARK: - Hygiene

    private var hygieneSection: some View {
        Section {
            Toggle("Strip store and debug metadata", isOn: $options.removeMetadataJunk)
            Toggle("Keep one language only", isOn: $options.forceLocalize)
        } header: {
            Text("Bundle hygiene")
        } footer: {
            Text("Removes SC_Info, .dSYM bundles and filesystem litter, none of which mean "
               + "anything in a re-signed app. Keeping one language deletes the other .lproj "
               + "folders, which on a large app can save hundreds of megabytes.")
        }
    }

    // MARK: - Deployment

    private var deploymentSection: some View {
        Section {
            LabeledField("Minimum iOS", placeholder: "Unchanged",
                         text: optionalBinding(\.minimumOSVersion),
                         keyboard: .decimalPad, monospaced: true)
        } header: {
            Text("Deployment target")
        } footer: {
            Text("Lowering this lets an app install on an older iOS version. It does not make "
               + "the app work there - if it calls an API that does not exist, it will crash "
               + "on launch.")
        }
    }

    // MARK: - Tweaks

    @ViewBuilder private var tweaksSection: some View {
        Section {
            if selectedTweaks.isEmpty {
                Text("No tweaks selected")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            } else {
                ForEach(selectedTweaks) { tweak in
                    HStack(spacing: 10) {
                        Image(systemName: tweak.kind == .deb ? "shippingbox" : "curlybraces")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tweak.name).lineLimit(1)
                            Text("\(tweak.dylibPaths.count) dylib"
                                 + (tweak.dylibPaths.count == 1 ? "" : "s"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !tweak.isPresent {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.caption)
                        }
                    }
                }
                .onMove { source, destination in
                    options.injectedTweakIDs.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    options.injectedTweakIDs.remove(atOffsets: offsets)
                }
            }

            if !availableTweaks.isEmpty {
                Menu {
                    ForEach(availableTweaks) { tweak in
                        Button(tweak.name) { options.injectedTweakIDs.append(tweak.id) }
                    }
                } label: {
                    Label("Add tweak", systemImage: "plus.circle")
                }
            } else if tweaks.tweaks.isEmpty {
                Text("Import a .dylib or .deb in Settings › Tweaks first.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !options.injectedTweakIDs.isEmpty {
                Toggle("Link weakly", isOn: $options.injectWeakly)
                Toggle("Inject into extensions", isOn: $options.injectIntoExtensions)
            }

            Toggle("Replace substrate with ElleKit", isOn: $options.replaceSubstrateWithElleKit)

            if options.replaceSubstrateWithElleKit && tweaks.elleKit == nil {
                Label("No ElleKit in the tweak library - the swap will be skipped.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            NavigationLink {
                StringListEditor(
                    title: "Remove dylibs",
                    placeholder: "libexample.dylib",
                    footer: "Load commands matching these names are stripped from the binary. "
                          + "Use this to drop a dylib the app already links against - a "
                          + "different substrate, or an older copy of a tweak you are replacing.",
                    values: $options.removedDylibNames)
            } label: {
                HStack {
                    Text("Remove dylibs")
                    Spacer()
                    Text(options.removedDylibNames.isEmpty
                         ? "None" : "\(options.removedDylibNames.count)")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Tweaks")
        } footer: {
            Text("Injected in the order shown. Weak linking lets the app still launch if a "
               + "dylib fails to load, which is the safer default for anything experimental.\n\n"
               + "A tweak's MobileSubstrate filter plist has no effect here: the dylib is "
               + "linked into the binary directly rather than being loaded selectively.")
        }
    }

    // MARK: - Info.plist

    private var plistSection: some View {
        Section {
            NavigationLink {
                PlistOverrideEditor(overrides: $options.plistOverrides)
            } label: {
                HStack {
                    Text("Set keys")
                    Spacer()
                    Text(options.plistOverrides.isEmpty
                         ? "None" : "\(options.plistOverrides.count)")
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                StringListEditor(
                    title: "Remove keys",
                    placeholder: "LSApplicationQueriesSchemes",
                    footer: "Keys deleted from Info.plist before signing. Removing a key the "
                          + "app relies on will break it, so this is a last resort rather than "
                          + "a first one.",
                    values: $options.removedPlistKeys)
            } label: {
                HStack {
                    Text("Remove keys")
                    Spacer()
                    Text(options.removedPlistKeys.isEmpty
                         ? "None" : "\(options.removedPlistKeys.count)")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Info.plist")
        } footer: {
            Text("Applied after every toggle above, so an explicit value here always wins.")
        }
    }

    // MARK: - Mechanics

    private var mechanicsSection: some View {
        Section {
            Toggle("Ad-hoc signature", isOn: $options.adhocSign)
            Toggle("SHA256 only", isOn: $options.sha256Only)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Compression")
                    Spacer()
                    Text("\(options.compressionLevel)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(options.compressionLevel) },
                    set: { options.compressionLevel = Int($0.rounded()) }
                ), in: 0...9, step: 1)
            }

            Toggle("Verbose zsign output", isOn: $options.verboseLogging)
        } header: {
            Text("Signing")
        } footer: {
            Text("An ad-hoc signature will not install on a stock device - it exists for "
               + "testing the pipeline without burning a certificate.\n\n"
               + "Compression 0 is fastest and largest, 9 slowest and smallest. On a big app "
               + "the difference is minutes.")
        }
    }

    // MARK: - Flow

    private var flowSection: some View {
        Section {
            Toggle("Install after signing", isOn: $options.installAfterSigning)
            if options.installAfterSigning {
                Toggle("Delete signed IPA afterwards", isOn: $options.deleteSignedAfterInstall)
            }
            Toggle("Dry run", isOn: $options.dryRun)
        } header: {
            Text("After signing")
        } footer: {
            Text(options.dryRun
                 ? "A dry run applies every option and reports what it found, then stops "
                 + "before signing. Nothing is produced and nothing is installed."
                 : "Deleting the signed IPA afterwards never touches the original, which is "
                 + "kept so the app can be re-signed when the certificate expires.")
        }
    }

    // MARK: - Derived

    /// Selected tweaks in the stored order. IDs that no longer resolve are
    /// dropped from display; `SigningService` refuses to sign if one is missing.
    private var selectedTweaks: [Tweak] {
        options.injectedTweakIDs.compactMap { tweaks.tweak(id: $0) }
    }

    private var availableTweaks: [Tweak] {
        tweaks.tweaks.filter { !options.injectedTweakIDs.contains($0.id) }
    }

    /// Bridges an optional String property to a TextField, treating empty text
    /// as "leave this alone" rather than as an empty value.
    private func optionalBinding(
        _ keyPath: WritableKeyPath<SigningOptions, String?>
    ) -> Binding<String> {
        Binding(
            get: { options[keyPath: keyPath] ?? "" },
            set: { options[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }
}

// MARK: - Field

private struct LabeledField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var monospaced = false

    init(_ label: String,
         placeholder: String,
         text: Binding<String>,
         keyboard: UIKeyboardType = .default,
         monospaced: Bool = false) {
        self.label = label
        self.placeholder = placeholder
        self._text = text
        self.keyboard = keyboard
        self.monospaced = monospaced
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField(placeholder, text: $text)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(keyboard)
                .font(monospaced ? .callout.monospaced() : .callout)
        }
    }
}

// MARK: - String list editor

/// Edits a plain list of strings. Used for dylib names and plist keys.
struct StringListEditor: View {

    let title: String
    let placeholder: String
    let footer: String
    @Binding var values: [String]

    @State private var draft = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField(placeholder, text: $draft)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.callout.monospaced())
                        .onSubmit(add)
                    Button(action: add) {
                        Image(systemName: "plus.circle.fill")
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text(footer)
            }

            if !values.isEmpty {
                Section {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        Text(value)
                            .font(.callout.monospaced())
                            .swipeActions {
                                Button(role: .destructive) {
                                    values.remove(at: index)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !values.contains(trimmed) else { return }
        values.append(trimmed)
        draft = ""
    }
}

// MARK: - Plist override editor

struct PlistOverrideEditor: View {

    @Binding var overrides: [PlistOverride]

    var body: some View {
        List {
            ForEach($overrides) { $override in
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Key", text: $override.key)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.callout.monospaced())

                    Picker("Type", selection: $override.type) {
                        ForEach(PlistOverride.ValueType.allCases, id: \.self) { type in
                            Text(type.rawValue).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)

                    valueField(for: $override)

                    if override.isComplete && override.plistValue == nil {
                        Label("Not a valid \(override.type.rawValue.lowercased()).",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }
            .onDelete { overrides.remove(atOffsets: $0) }

            Section {
                Button {
                    overrides.append(PlistOverride())
                } label: {
                    Label("Add key", systemImage: "plus.circle")
                }
            } footer: {
                Text("The type is explicit because a plist value's type is not guessable from "
                   + "what you typed. iOS silently ignores a boolean key set to the string "
                   + "\"true\", which is a genuinely hard bug to find afterwards.")
            }
        }
        .navigationTitle("Set keys")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func valueField(for override: Binding<PlistOverride>) -> some View {
        switch override.wrappedValue.type {
        case .boolean:
            Picker("Value", selection: Binding(
                get: { override.wrappedValue.value.lowercased() == "true" },
                set: { override.wrappedValue.value = $0 ? "true" : "false" }
            )) {
                Text("true").tag(true)
                Text("false").tag(false)
            }
            .pickerStyle(.segmented)

        case .integer:
            TextField("Value", text: override.value)
                .keyboardType(.numbersAndPunctuation)
                .font(.callout.monospaced())

        case .string:
            TextField("Value", text: override.value)
                .autocorrectionDisabled()
                .font(.callout.monospaced())
        }
    }
}
