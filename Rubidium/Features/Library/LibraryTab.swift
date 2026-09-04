//
//  LibraryTab.swift
//  Rubidium
//
//  Imported originals and the signed output built from them.
//

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist's UTImportedTypeDeclarations. Deriving these
    /// from the extension at runtime (UTType(filenameExtension:)) produces
    /// an ephemeral dyn.* identifier that the Files app's document-provider
    /// process doesn't reliably resolve the same way, which silently makes
    /// every matching file unselectable in the picker.
    static let ipa = UTType("com.rubidium.ipa")!
    static let mobileProvision = UTType("com.rubidium.mobileprovision")!
}

struct LibraryTab: View {

    private enum Section: String, CaseIterable {
        case unsigned = "Imported"
        case signed   = "Signed"
    }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var tweaks: TweakStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var section: Section = .unsigned
    @State private var searchText = ""
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var pendingSign: LibraryItem?
    @State private var shareURL: URL?
    @State private var activeInstallJob: InstallJob?

    /// Groups items that are the same app - same bundle ID, or same display
    /// name when an item has no bundle ID yet (metadata read failed) - so
    /// re-imports, re-signs, and old versions collapse into one row instead
    /// of scattering across the list.
    struct LibraryGroup: Identifiable {
        let key: String
        let items: [LibraryItem]
        var id: String { key }
        var newest: LibraryItem { items[0] }
    }

    private func grouped(_ items: [LibraryItem]) -> [LibraryGroup] {
        let buckets = Dictionary(grouping: items) { $0.bundleIdentifier ?? "name:\($0.displayName)" }
        return buckets.map { key, items in
            LibraryGroup(key: key, items: items.sorted { $0.createdAt > $1.createdAt })
        }.sorted { $0.newest.createdAt > $1.newest.createdAt }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()

                Picker("Section", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                content
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        importing = true
                    } label: {
                        Label("Import IPA", systemImage: "plus")
                    }
                }
            }
            // SwiftUI's .fileImporter proved unreliable here (see
            // DocumentPicker.swift) - a plain UIKit document picker sidesteps
            // it. .data rides along with .ipa: another sideloading tool
            // (AltStore, SideStore, ...) commonly declares its own UTI for
            // this extension too, and LaunchServices arbitration doesn't
            // guarantee ours wins, which otherwise leaves .ipa files
            // resolving to a type our filter doesn't match.
            .sheet(isPresented: $importing) {
                DocumentPicker(contentTypes: [.ipa, .data],
                              tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                    handleImport(urls)
                }
            }
            .alert("Import failed",
                   isPresented: Binding(get: { errorMessage != nil },
                                        set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .sheet(item: $pendingSign) { item in
                PrepareSignSheet(item: item)
            }
            .sheet(item: Binding(get: { shareURL.map(ExportItem.init) },
                                 set: { shareURL = $0?.url })) { item in
                ShareSheet(items: [item.url])
            }
            .sheet(item: $activeInstallJob) { job in
                InstallSheet(job: job)
            }
        }
    }

    // MARK: Content

    private var filteredItems: [LibraryItem] {
        let items = section == .unsigned ? library.unsigned : library.signed
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
            || ($0.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder private var content: some View {
        let allItems = section == .unsigned ? library.unsigned : library.signed
        let groups = grouped(filteredItems)

        if allItems.isEmpty {
            emptyState
        } else if groups.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search Library")
        } else {
            List {
                ForEach(groups) { group in
                    if group.items.count == 1 {
                        row(for: group.items[0])
                    } else {
                        NavigationLink {
                            LibraryGroupDetailView(displayName: group.newest.displayName,
                                                   items: group.items,
                                                   pendingSign: $pendingSign,
                                                   shareURL: $shareURL,
                                                   onTap: handleTap,
                                                   onDelete: library.delete)
                        } label: {
                            LibraryGroupRow(group: group)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search Library")
        }
    }

    private func row(for item: LibraryItem) -> some View {
        LibraryRow(item: item)
            .contentShape(Rectangle())
            .onTapGesture { handleTap(item) }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    library.delete(item)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .swipeActions(edge: .leading) {
                if item.kind == .unsigned {
                    Button {
                        pendingSign = item
                    } label: {
                        Label("Sign", systemImage: "signature")
                    }
                    .tint(.accentColor)
                } else {
                    Button {
                        shareURL = item.fileURL
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .tint(.accentColor)
                }
            }
    }

    private func handleTap(_ item: LibraryItem) {
        if item.kind == .unsigned {
            pendingSign = item
        } else {
            installSigned(item)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if section == .unsigned {
            EmptyStateView(icon: "shippingbox",
                           title: "No unsigned apps",
                           message: "Import an .ipa from Files to sign it with your certificate.") {
                Button("Import IPA") { importing = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            EmptyStateView(icon: "signature",
                           title: "Nothing signed yet",
                           message: "Sign an app from the Imported tab and it will appear here.")
        }
    }

    // MARK: Actions

    private func handleImport(_ urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            try library.importIPA(from: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func installSigned(_ item: LibraryItem) {
        let context = InstallContext(tls: tls,
                                     certificates: certificates,
                                     library: library,
                                     installed: installed,
                                     tweaks: tweaks)
        Task { @MainActor in
            activeInstallJob = await installer.install(item, context: context)
        }
    }
}

// MARK: - Row

private struct LibraryRow: View {
    let item: LibraryItem

    var body: some View {
        HStack(spacing: 12) {
            LibraryItemIconView(item: item)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                if let bundleIdentifier = item.bundleIdentifier {
                    Text(bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 6) {
                    if let version = item.version {
                        Text("v\(version)")
                    }
                    Text(item.formattedSize)
                    if !item.fileExists {
                        Text("File missing")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

/// The icon extracted from the item's IPA, if IPAIconReader found one, with
/// the old symbol-tile look as a fallback for the common case where it
/// didn't (an asset-catalog-packed icon, which this can't read).
private struct LibraryItemIconView: View {
    let item: LibraryItem

    var body: some View {
        Group {
            if let image = UIImage(contentsOfFile: item.iconURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                Image(systemName: item.kind == .signed ? "checkmark.seal.fill" : "shippingbox.fill")
                    .font(.title3)
                    .foregroundStyle(item.kind == .signed ? Color.green : Color.secondary)
            }
        }
        .frame(width: 30, height: 30)
    }
}

// MARK: - Grouped row

private struct LibraryGroupRow: View {
    let group: LibraryTab.LibraryGroup

    var body: some View {
        HStack(spacing: 12) {
            LibraryItemIconView(item: group.newest)

            VStack(alignment: .leading, spacing: 3) {
                Text(group.newest.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                if let bundleIdentifier = group.newest.bundleIdentifier {
                    Text(bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text("\(group.items.count) versions")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Grouped detail

private struct LibraryGroupDetailView: View {
    let displayName: String
    let items: [LibraryItem]
    @Binding var pendingSign: LibraryItem?
    @Binding var shareURL: URL?
    let onTap: (LibraryItem) -> Void
    let onDelete: (LibraryItem) -> Void

    var body: some View {
        List {
            ForEach(items) { item in
                LibraryRow(item: item)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(item) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            onDelete(item)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        if item.kind == .unsigned {
                            Button {
                                pendingSign = item
                            } label: {
                                Label("Sign", systemImage: "signature")
                            }
                            .tint(.accentColor)
                        } else {
                            Button {
                                shareURL = item.fileURL
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            .tint(.accentColor)
                        }
                    }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ExportItem: Identifiable {
    let url: URL
    var id: URL { url }
}
