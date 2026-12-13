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

    /// Which apps the search covers.
    private enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case signed = "Signed"
        case notSigned = "Not Signed"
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
    /// True from the tap on Install until the install job exists; see `installItem`.
    @State private var isStartingInstall = false
    @State private var errorMessage: String?
    @State private var pendingSign: LibraryItem?
    @State private var shareURL: URL?
    @State private var activeInstallJob: InstallJob?
    @State private var pendingDelete: LibraryEntry?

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
            .confirmationDialog(pendingDelete.map { "Delete \($0.shown.displayName)?" } ?? "",
                                isPresented: Binding(get: { pendingDelete != nil },
                                                     set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingDelete) { entry in
                Button("Delete App", role: .destructive) { library.delete(entry) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text(Self.deleteMessage(for: entry))
            }
        }
    }

    // MARK: Content

    private func matching(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped = entries.filter { entry in
            switch scope {
            case .all:       return true
            case .signed:    return entry.latestSigned != nil
            case .notSigned: return entry.latestSigned == nil
            }
        }
        guard !query.isEmpty else { return scoped }
        return scoped.filter { entry in
            entry.items.contains {
                $0.displayName.localizedCaseInsensitiveContains(query)
                || ($0.bundleIdentifier ?? "").localizedCaseInsensitiveContains(query)
            }
        }
    }

    /// One row per app, newest activity first.
    ///
    /// An app used to take two rows once it was signed: the imported file
    /// under Imported and the signed copy under Signed. A row now carries
    /// both, says whether the app is signed, and offers the one thing to do
    /// next. Two builds of the same bundle identifier are still two rows,
    /// because they are two different apps to sign, install and delete.
    @ViewBuilder private var content: some View {
        let all = library.entries
        let entries = matching(all)

        if all.isEmpty {
            emptyState
        } else if entries.isEmpty {
            EmptyStateView(icon: "magnifyingglass",
                           title: "No matches",
                           message: searchText.isEmpty ? "No apps here."
                                                       : "Nothing matches \"\(searchText)\".")
                .searchable(text: $searchText, prompt: "Search")
                .compatSearchScopes($scope, options: Scope.allCases) { $0.rawValue }
        } else {
            List {
                ForEach(entries) { entry in
                    row(for: entry)
                }
            }
            .listStyle(.plain)
            .searchable(text: $searchText, prompt: "Search")
            .compatSearchScopes($scope, options: Scope.allCases) { $0.rawValue }
        }
    }

    private func row(for entry: LibraryEntry) -> some View {
        let status = LibraryEntryStatus(entry: entry,
                                        certificates: certificates.certificates,
                                        signsOnInstall: preferences.usesUnifiedInstall)
        return LibraryRow(entry: entry, status: status)
            .contentShape(Rectangle())
            .onTapGesture { perform(status.action) }
            // The row is one action, so VoiceOver reads it as one button.
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { perform(status.action) }
            .swipeActions(edge: .trailing) {
                Button {
                    requestDelete(entry)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
            }
            .swipeActions(edge: .leading) {
                if let original = entry.original, original.fileExists {
                    Button {
                        pendingSign = original
                    } label: {
                        Label(entry.latestSigned == nil ? "Sign" : "Sign Again",
                              systemImage: "signature")
                    }
                    .tint(.accentColor)
                }
                if let signed = entry.latestSigned, signed.fileExists {
                    Button {
                        shareURL = signed.fileURL
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .tint(.indigo)
                }
            }
            .contextMenu {
                if let signed = entry.latestSigned, signed.fileExists {
                    Button {
                        installItem(signed)
                    } label: {
                        Label("Install", systemImage: "arrow.down.app")
                    }
                }
                if let original = entry.original, original.fileExists {
                    Button {
                        pendingSign = original
                    } label: {
                        Label(entry.latestSigned == nil ? "Sign" : "Sign Again",
                              systemImage: "signature")
                    }
                }
                if let signed = entry.latestSigned, signed.fileExists {
                    Button {
                        shareURL = signed.fileURL
                    } label: {
                        Label("Export Signed IPA", systemImage: "square.and.arrow.up")
                    }
                }
                Button(role: .destructive) {
                    requestDelete(entry)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
    }

    private func perform(_ action: LibraryEntryStatus.Action) {
        switch action {
        case .install(let item): installItem(item)
        case .sign(let item):    pendingSign = item
        case .none:              break
        }
    }

    /// Deleting one file goes straight through, as it always has. Deleting an
    /// app that has both an original and signed copies asks first, because
    /// the original is what a later re-sign would need.
    private func requestDelete(_ entry: LibraryEntry) {
        if entry.items.count > 1 {
            pendingDelete = entry
        } else {
            library.delete(entry)
        }
    }

    static func deleteMessage(for entry: LibraryEntry) -> String {
        let copies = entry.signedCopies.count
        let signedPart = copies == 1 ? "its signed copy" : "its \(copies) signed copies"
        if entry.original != nil {
            return "This removes the imported IPA and \(signedPart). Signing it again later "
                 + "means getting the IPA again."
        }
        return "This removes \(signedPart)."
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

    private func installItem(_ item: LibraryItem) {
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

/// Where an app in the Library stands, and what tapping its row does.
struct LibraryEntryStatus: Equatable {

    enum Action: Equatable {
        case install(LibraryItem)
        case sign(LibraryItem)
        case none
    }

    enum State: Equatable {
        case signed
        case notSigned
        case certificateExpired
        case certificateRemoved
        case fileMissing
    }

    let state: State
    let action: Action
    /// Unified Install has one verb for every app: Install on an app that
    /// still needs signing opens the sign sheet, which signs and installs.
    let signsOnInstall: Bool

    init(entry: LibraryEntry,
         certificates: [StoredCertificate],
         signsOnInstall: Bool,
         fileExists: (LibraryItem) -> Bool = { $0.fileExists }) {
        self.signsOnInstall = signsOnInstall
        let original = entry.original.flatMap { fileExists($0) ? $0 : nil }
        let signed = entry.latestSigned.flatMap { fileExists($0) ? $0 : nil }

        guard let signed else {
            state = original != nil ? .notSigned : .fileMissing
            action = original.map(Action.sign) ?? .none
            return
        }

        // A signed copy whose certificate is gone or expired installs and then
        // refuses to open, so the next step is to sign again, from the
        // original when there is one.
        let signedState: State
        if let certificateID = signed.certificateID {
            if let certificate = certificates.first(where: { $0.id == certificateID }) {
                signedState = certificate.status.isCritical ? .certificateExpired : .signed
            } else {
                signedState = .certificateRemoved
            }
        } else {
            signedState = .signed
        }

        state = signedState
        if signedState == .signed {
            action = .install(signed)
        } else if let original {
            action = .sign(original)
        } else {
            // Nothing to sign from, so installing is the only thing left to try.
            action = .install(signed)
        }
    }

    var actionLabel: String? {
        switch action {
        case .install: return "Install"
        case .sign:    return signsOnInstall ? "Install" : "Sign"
        case .none:    return nil
        }
    }

    var stateLabel: String {
        switch state {
        case .signed:             return "Signed"
        case .notSigned:          return "Not signed"
        case .certificateExpired: return "Certificate expired"
        case .certificateRemoved: return "Certificate removed"
        case .fileMissing:        return "File missing"
        }
    }

    var stateSymbol: String {
        switch state {
        case .signed:             return "checkmark.seal.fill"
        case .notSigned:          return "seal"
        case .certificateExpired, .certificateRemoved: return "exclamationmark.triangle.fill"
        case .fileMissing:        return "questionmark.folder.fill"
        }
    }

    var stateColor: Color {
        switch state {
        case .signed:             return .green
        case .notSigned:          return .secondary
        case .certificateExpired, .certificateRemoved: return .orange
        case .fileMissing:        return .red
        }
    }
}

private struct LibraryRow: View {
    let entry: LibraryEntry
    let status: LibraryEntryStatus

    @Environment(\.horizontalSizeClass) private var sizeClass

    private var item: LibraryItem { entry.shown }

    var body: some View {
        AdaptiveLockup {
            LibraryItemIconView(items: [entry.shown] + entry.items, isSigned: entry.latestSigned != nil)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body.weight(.semibold))
                    .lockupLineLimit(1)

                if let subtitle {
                    Text(verbatim: displayedSubtitle ?? subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lockupLineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel(Text(verbatim: subtitle))
                }

                // Colour is not the only signal: the words say the state.
                // An HStack rather than a Label: Label pads its icon to the
                // width of a list row's icon column, which leaves a wide gap
                // at caption size.
                HStack(spacing: 4) {
                    Image(systemName: CompatibleSymbol.name(status.stateSymbol))
                        .foregroundStyle(status.stateColor)
                        .accessibilityHidden(true)
                    Text(status.stateLabel)
                        .foregroundStyle(status.state == .notSigned ? Color.secondary : status.stateColor)
                        .lockupLineLimit(1)
                }
                .font(.caption.weight(.medium))
            }
        } accessory: {
            // A label, not a Button: the whole row already carries this
            // action through its tap gesture, and a real Button inside it
            // fires alongside that gesture rather than instead of it.
            // The same capsule as Get everywhere else: 17pt semibold, 74 x 32.
            if let label = status.actionLabel {
                Text(label)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 16)
                    .frame(minWidth: 74, minHeight: 32)
                    .background(Capsule().fill(Color(.tertiarySystemFill)))
            }
        }
        .padding(.vertical, sizeClass == .regular ? 12 : 0)
    }

    /// Version and identifier on one line, the way the rest of the app names
    /// a build.
    private var subtitle: String? {
        let parts = [item.version, item.bundleIdentifier].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{2022} ")
    }

    /// `subtitle` with the identifier breaking only after its dots, so at
    /// the accessibility sizes it is not hyphenated like a word.
    private var displayedSubtitle: String? {
        let parts = [item.version, item.bundleIdentifier.map(Text.wrappingAtDots)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{2022} ")
    }
}

/// The icon extracted from the app's IPA, if IPAIconReader found one, with a
/// symbol tile as a fallback for the common case where it didn't (an
/// asset-catalog-packed icon, which this can't read). The signed copy's icon
/// is tried first, since signing can change it, then the original's.
private struct LibraryItemIconView: View {
    let items: [LibraryItem]
    let isSigned: Bool
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let image = items.lazy.compactMap({ UIImage(contentsOfFile: $0.iconURL.path) }).first {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .overlay(
                        Image(systemName: isSigned ? "checkmark.seal.fill" : "shippingbox.fill")
                            .font(.system(size: size * 0.4))
                            .foregroundStyle(isSigned ? AnyShapeStyle(Color.green)
                                                      : AnyShapeStyle(.secondary))
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}


struct ExportItem: Identifiable {
    let url: URL
    var id: URL { url }
}
