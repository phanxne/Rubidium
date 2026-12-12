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
    @EnvironmentObject private var preferences: Preferences
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var scope: Scope = .all
    @State private var importing = false
    /// True from the tap on Install until the install job exists; see `installSigned`.
    @State private var isStartingInstall = false
    @State private var errorMessage: String?
    @State private var pendingSign: LibraryItem?
    @State private var shareURL: URL?
    @State private var activeInstallJob: InstallJob?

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
                              tintColor: UIColor(theme.accent(for: colorScheme)),
                              removesCopiesAfterPick: true) { urls in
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

    /// Newest first, and one row per build.
    ///
    /// Builds of the same bundle identifier used to collapse into a single
    /// "N versions" row that pushed a screen of its own. Two builds of one app
    /// are two different things to sign, install and delete, and hiding the
    /// second one behind a chevron made the commonest case - the same app
    /// downloaded twice - the one that took an extra tap to work with.
    private func listed(_ items: [LibraryItem]) -> [LibraryItem] {
        matching(items).sorted { $0.createdAt > $1.createdAt }
    }

    @ViewBuilder private var content: some View {
        if preferences.usesUnifiedInstall {
            unifiedContent
        } else {
            splitContent
        }
    }

    /// One section, one row per app, one verb.
    ///
    /// The split below is honest about how signing works - a file comes in,
    /// a different file comes out - and that is exactly what Unified Install
    /// is for people who do not want to think about. So the row carries
    /// whichever copy exists, Install means "make this runnable and run it",
    /// and the sign step happens on the way rather than as a thing to do
    /// first.
    @ViewBuilder private var unifiedContent: some View {
        let items = listed(library.unifiedItems)

        if library.unifiedItems.isEmpty {
            emptyState
        } else if items.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search")
        } else {
            List {
                ForEach(items) { item in
                    row(for: item)
                }
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search")
        }
    }

    @ViewBuilder private var splitContent: some View {
        let signed = scope == .imported ? [] : listed(library.signed)
        let unsigned = scope == .signed ? [] : listed(library.unsigned)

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
                section("Signed", items: signed)
                section("Imported", items: unsigned)
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search")
            .compatSearchScopes($scope, options: Scope.allCases) { $0.rawValue }
        }
    }

    @ViewBuilder
    private func section(_ title: String, items: [LibraryItem]) -> some View {
        if !items.isEmpty {
            SwiftUI.Section {
                ForEach(items) { item in
                    row(for: item)
                }
            } header: {
                SectionHeaderLabel(title: title, count: items.count)
            }
        }
    }

    private func row(for item: LibraryItem) -> some View {
        LibraryRow(item: item, isUnified: preferences.usesUnifiedInstall)
            .contentShape(Rectangle())
            .onTapGesture { handleTap(item) }
            // The row is one action, so VoiceOver reads it as one button.
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { handleTap(item) }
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
        // The sheet only exists once install() returns, and the server is
        // claimed after several suspension points inside it, so a second tap
        // in that window would start a second job and tear down the first
        // job's listener.
        guard !isStartingInstall else { return }
        isStartingInstall = true
        Task { @MainActor in
            defer { isStartingInstall = false }
            activeInstallJob = await installer.install(item, context: context)
        }
    }
}

// MARK: - Row

private struct LibraryRow: View {
    let item: LibraryItem
    /// Unified Install has one verb for both kinds - see `unifiedContent`.
    var isUnified = false

    @Environment(\.horizontalSizeClass) private var sizeClass

    private var actionLabel: String {
        if isUnified { return "Install" }
        return item.kind == .unsigned ? "Sign" : "Install"
    }

    var body: some View {
        AdaptiveLockup {
            LibraryItemIconView(item: item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body.weight(.semibold))
                    .lockupLineLimit(1)

                Text(verbatim: displayedSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(item.fileExists ? AnyShapeStyle(.secondary)
                                                     : AnyShapeStyle(Color.red))
                    .lockupLineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel(Text(verbatim: subtitle))
            }
        } accessory: {
            // A label, not a Button: the whole row already carries this
            // action through its tap gesture, and a real Button inside it
            // fires alongside that gesture rather than instead of it.
            // The same capsule as Get everywhere else: 17pt semibold, 74 x 32.
            Text(actionLabel)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 16)
                .frame(minWidth: 74, minHeight: 32)
                .background(Capsule().fill(Color(.tertiarySystemFill)))
        }
        .padding(.vertical, sizeClass == .regular ? 12 : 0)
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

    /// `subtitle` with the identifier breaking only after its dots, so at
    /// the accessibility sizes it is not hyphenated like a word.
    private var displayedSubtitle: String {
        guard item.fileExists else { return subtitle }
        return [item.version, item.bundleIdentifier.map(Text.wrappingAtDots)]
            .compactMap { $0 }
            .joined(separator: " \u{2022} ")
    }
}

/// The icon extracted from the item's IPA, if IPAIconReader found one, with
/// the old symbol-tile look as a fallback for the common case where it
/// didn't (an asset-catalog-packed icon, which this can't read).
private struct LibraryItemIconView: View {
    let item: LibraryItem
    var size: CGFloat = 64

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


struct ExportItem: Identifiable {
    let url: URL
    var id: URL { url }
}
