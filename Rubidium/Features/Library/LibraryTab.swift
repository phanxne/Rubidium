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

    /// Which half of the Library the search covers. Both sections are always
    /// drawn; this narrows what a query is allowed to match.
    private enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case signed = "Signed"
        case imported = "Imported"
        var id: String { rawValue }
    }


    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var tls: TLSIdentityStore
    @EnvironmentObject private var installed: InstalledStore
    @EnvironmentObject private var installer: InstallCoordinator
    @EnvironmentObject private var tweaks: TweakStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var scope: Scope = .all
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
        NavStack {
            VStack(spacing: 0) {
                CertificateExpiryBanner()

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

    private func matching(_ items: [LibraryItem]) -> [LibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
            || ($0.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder private var content: some View {
        let signed = scope == .imported ? [] : grouped(matching(library.signed))
        let unsigned = scope == .signed ? [] : grouped(matching(library.unsigned))

        if library.signed.isEmpty && library.unsigned.isEmpty {
            emptyState
        } else if signed.isEmpty && unsigned.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search")
        } else {
            List {
                // Signed first: it is the half of the Library a person came
                // here to launch, and the imported originals below it are the
                // raw material they were built from.
                section("Signed", groups: signed)
                section("Imported", groups: unsigned)
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search")
            .compatSearchScopes($scope, options: Scope.allCases) { $0.rawValue }
        }
    }

    @ViewBuilder
    private func section(_ title: String, groups: [LibraryGroup]) -> some View {
        if !groups.isEmpty {
            SwiftUI.Section {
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
            } header: {
                sectionHeader(title, count: groups.reduce(0) { $0 + $1.items.count })
            }
        }
    }

    /// The section's name in ink at title weight, with the count pushed to
    /// the far edge - a heading rather than the small grey caps a plain
    /// `Section` header would draw.
    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.title3.bold())
                // An explicit colour, not `.primary`: a List header resolves
                // the hierarchical styles against its own secondary default
                // and the heading comes out grey.
                .foregroundColor(.primary)
            Spacer()
            Text("\(count)")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 22, minHeight: 22)
                .background(Circle().fill(Color(.tertiarySystemFill)))
        }
        .textCase(nil)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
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

    private var emptyState: some View {
        EmptyStateView(icon: "shippingbox",
                       title: "Nothing in your Library",
                       message: "Import an .ipa from Files, or Get one from Discover, "
                              + "and it shows up here to sign.") {
            Button("Import IPA") { importing = true }
                .buttonStyle(.borderedProminent)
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
        HStack(spacing: 18) {
            LibraryItemIconView(item: item)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(item.fileExists ? AnyShapeStyle(.secondary)
                                                     : AnyShapeStyle(Color.red))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            // A label, not a Button: the whole row already carries this
            // action through its tap gesture, and a real Button inside it
            // fires alongside that gesture rather than instead of it.
            Text(item.kind == .unsigned ? "Sign" : "Install")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
        }
        .padding(.vertical, 12)
    }

    /// Version and identifier on one line, the way the rest of the app names
    /// a build. The missing-file case takes the line over outright - an
    /// identifier is not worth reading for a row that cannot be signed.
    private var subtitle: String {
        guard item.fileExists else { return "File missing" }
        return [item.version, item.bundleIdentifier]
            .compactMap { $0 }
            .joined(separator: " \u{2022} ")
    }
}

/// The icon extracted from the item's IPA, if IPAIconReader found one, with
/// the old symbol-tile look as a fallback for the common case where it
/// didn't (an asset-catalog-packed icon, which this can't read).
private struct LibraryItemIconView: View {
    let item: LibraryItem
    var size: CGFloat = 57

    var body: some View {
        Group {
            if let image = UIImage(contentsOfFile: item.iconURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .overlay(
                        Image(systemName: item.kind == .signed
                              ? "checkmark.seal.fill" : "shippingbox.fill")
                            .font(.system(size: size * 0.4))
                            .foregroundStyle(item.kind == .signed
                                             ? AnyShapeStyle(Color.green)
                                             : AnyShapeStyle(.secondary))
                    )
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Grouped row

private struct LibraryGroupRow: View {
    let group: LibraryTab.LibraryGroup

    var body: some View {
        HStack(spacing: 18) {
            LibraryItemIconView(item: group.newest)

            VStack(alignment: .leading, spacing: 2) {
                Text(group.newest.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)

                Text("\(group.items.count) versions"
                     + (group.newest.bundleIdentifier.map { " \u{2022} " + $0 } ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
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
