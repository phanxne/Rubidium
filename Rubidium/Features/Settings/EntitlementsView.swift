//
//  EntitlementsView.swift
//  Rubidium
//
//  Reading and overriding entitlements.
//
//  By default zsign hands the app the provisioning profile's entitlements
//  wholesale, which is the highest-success-rate choice and what Rubidium does
//  unless told otherwise. A custom plist replaces that set entirely - not merges
//  into it - and that distinction is the whole reason the diff below exists:
//  dropping an entitlement the app needs produces a signed app that installs
//  fine and then misbehaves at runtime, which is a miserable thing to debug.
//
//  Rubidium shows what the *profile* grants and what a custom file *would*
//  grant. It does not read the entitlements already embedded in the app binary:
//  that lives inside the code signature, and parsing it would mean writing the
//  Mach-O and CMS code this project deliberately does not have.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Section for the options editor

/// The entitlements row set, embedded in `SigningOptionsEditor`.
struct EntitlementsSection: View {

    @Binding var customPath: String?

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var optionsStore: SigningOptionsStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var picking = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            if let customPath {
                VStack(alignment: .leading, spacing: 2) {
                    Text(URL(fileURLWithPath: customPath).lastPathComponent)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Replaces the profile's entitlements entirely")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let profile = referenceProfile {
                    NavigationLink {
                        EntitlementDiffView(profile: profile,
                                            customPath: customPath,
                                            certificateName: certificates.defaultCertificate?.name
                                                ?? "the profile")
                    } label: {
                        Label("Compare with profile", systemImage: "arrow.left.arrow.right")
                    }
                }

                Button("Replace file") { picking = true }
                Button(role: .destructive) {
                    remove(customPath)
                } label: {
                    Text("Use the profile's entitlements")
                }
            } else {
                Button {
                    picking = true
                } label: {
                    Label("Use a custom entitlements plist", systemImage: "doc.badge.gearshape")
                }
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Entitlements")
        } footer: {
            Text(customPath == nil
                 ? "By default the app gets whatever the provisioning profile grants. That is "
                 + "almost always what you want - a custom file is only needed when an "
                 + "entitlement has to be removed."
                 : "A custom file replaces the profile's entitlements rather than adding to "
                 + "them. Anything you leave out, the app no longer has.")
        }
        // SwiftUI's .fileImporter proved unreliable here (see
        // DocumentPicker.swift) - a plain UIKit document picker sidesteps it,
        // and lets the type filter go back to just the real types.
        .sheet(isPresented: $picking) {
            DocumentPicker(contentTypes: [.propertyList, .xml],
                          tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                errorMessage = nil
                guard let url = urls.first else { return }
                do {
                    let previous = customPath
                    customPath = try copyIntoStorage(url).path
                    if let previous { discardIfUnreferenced(previous) }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// The profile to diff against. There is no certificate selected on the
    /// global settings screen, so the default one stands in - and the diff view
    /// says whose it is.
    private var referenceProfile: ProvisioningProfile? {
        guard let certificate = certificates.defaultCertificate else { return nil }
        return try? certificates.profile(for: certificate)
    }

    /// A file chosen in Files stops being readable once the picker's security
    /// scope is released, so it is copied in immediately.
    private func copyIntoStorage(_ url: URL) throws -> URL {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let destination = Paths.entitlements
            .appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try data.write(to: destination, options: .atomic)
        return destination
    }

    private func remove(_ path: String) {
        customPath = nil
        discardIfUnreferenced(path)
    }

    /// Deletes a stored copy once nothing saved points at it.
    ///
    /// Every pick writes a fresh UUID-named file, so a replaced or cleared one
    /// would otherwise sit in Application Support forever. The file may still
    /// be named by a preset, a per-app override or the defaults, which hold
    /// their own copy of the path, so it is only removed when none of them do.
    /// The check waits a moment because the screen that owns the binding
    /// writes its change to the store a beat after this one sets it; looking
    /// straight away would still see the path being replaced.
    private func discardIfUnreferenced(_ path: String) {
        let directory = Paths.entitlements.path
        guard path.hasPrefix(directory) else { return }
        let store = optionsStore
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            let saved = [store.defaults]
                + store.presets.map(\.options)
                + Array(store.overrides.values)
            guard !saved.contains(where: { $0.customEntitlementsPath == path }) else { return }
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}

// MARK: - Diff

struct EntitlementDiffView: View {

    let profile: ProvisioningProfile
    let customPath: String
    let certificateName: String

    private var custom: [String: Any] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: customPath)),
              let parsed = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any] else { return [:] }
        return parsed
    }

    var body: some View {
        List {
            let comparison = EntitlementComparison(profile: profile.entitlements, custom: custom)

            if custom.isEmpty {
                Section {
                    Label("The custom file is empty or could not be read as a property list.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if !comparison.removed.isEmpty {
                Section {
                    ForEach(comparison.removed, id: \.self) { key in
                        EntitlementRow(key: key,
                                       value: EntitlementComparison.describe(profile.entitlements[key]),
                                       tint: .red,
                                       symbol: "minus.circle.fill")
                    }
                } header: {
                    Text("Lost")
                } footer: {
                    Text("Granted by the profile but absent from the custom file. The signed "
                       + "app will not have these. Anything the app actually uses - push "
                       + "notifications, app groups, keychain sharing - will fail at runtime "
                       + "with no error at install time.")
                }
            }

            if !comparison.added.isEmpty {
                Section {
                    ForEach(comparison.added, id: \.self) { key in
                        EntitlementRow(key: key,
                                       value: EntitlementComparison.describe(custom[key]),
                                       tint: .orange,
                                       symbol: "plus.circle.fill")
                    }
                } header: {
                    Text("Not in the profile")
                } footer: {
                    Text("Requested by the custom file but not granted by the profile. Signing "
                       + "usually fails outright when an entitlement is not authorised.")
                }
            }

            if !comparison.changed.isEmpty {
                Section("Changed") {
                    ForEach(comparison.changed, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(identifier: key)
                                .font(.caption.monospaced())
                            Text(EntitlementComparison.describe(profile.entitlements[key]))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.red)
                            Text(EntitlementComparison.describe(custom[key]))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.green)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !comparison.identical.isEmpty {
                Section("Unchanged") {
                    ForEach(comparison.identical, id: \.self) { key in
                        EntitlementRow(key: key,
                                       value: EntitlementComparison.describe(custom[key]),
                                       tint: .secondary,
                                       symbol: "equal.circle")
                    }
                }
            }
        }
        .navigationTitle("Entitlements")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            Text("Comparing against \(certificateName)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(.bar)
        }
    }
}

// MARK: - Comparison

struct EntitlementComparison {

    let added: [String]
    let removed: [String]
    let changed: [String]
    let identical: [String]

    init(profile: [String: Any], custom: [String: Any]) {
        let profileKeys = Set(profile.keys)
        let customKeys = Set(custom.keys)

        added   = customKeys.subtracting(profileKeys).sorted()
        removed = profileKeys.subtracting(customKeys).sorted()

        var changed: [String] = []
        var identical: [String] = []
        for key in profileKeys.intersection(customKeys).sorted() {
            // Entitlement values are plist primitives, arrays and dictionaries.
            // Comparing their descriptions is not a deep equality check, but it
            // is stable for every shape Apple actually issues.
            if Self.describe(profile[key]) == Self.describe(custom[key]) {
                identical.append(key)
            } else {
                changed.append(key)
            }
        }
        self.changed = changed
        self.identical = identical
    }

    /// A stable one-line rendering of a plist value.
    static func describe(_ value: Any?) -> String {
        switch value {
        case let string as String:  return string

        // NSNumber must be matched before Bool: every NSNumber casts to Bool
        // successfully in Swift, so `case let bool as Bool` would render the
        // integer 2 as "true". Property-list booleans are CFBoolean and are
        // told apart by their CoreFoundation type, not by their value.
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID()
                ? (number.boolValue ? "true" : "false")
                : number.stringValue

        case let bool as Bool:      return bool ? "true" : "false"
        case let array as [Any]:    return "[" + array.map { describe($0) }.joined(separator: ", ") + "]"
        case let dictionary as [String: Any]:
            let pairs = dictionary.keys.sorted().map { "\($0): \(describe(dictionary[$0]))" }
            return "{" + pairs.joined(separator: ", ") + "}"
        case .none:                 return "(absent)"
        default:                    return String(describing: value!)
        }
    }
}

private struct EntitlementRow: View {
    let key: String
    let value: String
    let tint: Color
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.caption)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(identifier: key)
                    .font(.caption.monospaced())
                Text(value)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 1)
    }
}

// MARK: - Profile viewer

/// Read-only list of what a profile grants, with an export so it can be edited
/// into a custom entitlements file.
struct ProfileEntitlementsView: View {

    let profile: ProvisioningProfile
    let title: String

    @State private var shareURL: URL?

    var body: some View {
        List {
            Section {
                ForEach(profile.entitlements.keys.sorted(), id: \.self) { key in
                    EntitlementRow(key: key,
                                   value: EntitlementComparison.describe(profile.entitlements[key]),
                                   tint: .secondary,
                                   symbol: "checkmark.circle")
                }
            } header: {
                Text("\(profile.entitlements.count) entitlements")
            } footer: {
                Text("These are applied to the app as-is unless a custom entitlements file is "
                   + "set in the signing options.")
            }

            Section {
                Button {
                    shareURL = export()
                } label: {
                    Label("Export as plist", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("Export, delete what you do not want, then set the result as a custom "
                   + "entitlements file. Do not add entitlements the profile does not grant - "
                   + "signing will fail.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(get: { shareURL.map(ExportedFile.init) },
                             set: { shareURL = $0?.url })) { file in
            ShareSheet(items: [file.url])
        }
    }

    private func export() -> URL? {
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: profile.entitlements, format: .xml, options: 0) else { return nil }

        let url = Paths.entitlements
            .appendingPathComponent("\(profile.uuid)-entitlements.plist")
        try? data.write(to: url, options: .atomic)
        return url
    }
}

struct ExportedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
