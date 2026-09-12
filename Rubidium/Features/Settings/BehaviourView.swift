//
//  BehaviourView.swift
//  Rubidium
//
//  The switches that change what the app does rather than how it looks.
//
//  Each of these turns off or replaces a whole subsystem, so each one gets a
//  footer saying plainly what stops working. A switch whose effect the reader
//  has to discover by flipping it is a switch most people leave alone.
//

import SwiftUI

struct BehaviourView: View {

    @EnvironmentObject private var preferences: Preferences
    @EnvironmentObject private var library: LibraryStore

    /// How many originals a merge would delete, and how much that frees.
    /// Non-nil while the confirmation is up.
    @State private var pendingMerge: (count: Int, bytes: Int64)?

    var body: some View {
        List {
            Section {
                Toggle("Disable App Store Info", isOn: $preferences.disablesAppStoreInfo)
            } footer: {
                Text("Stops every lookup against Apple: names, icons, categories, ratings, "
                   + "charts and reviews. Apps are called what their repository calls them and "
                   + "categorised by keyword, and the parts of Discover that only rank by App "
                   + "Store data stop appearing. Nothing already downloaded is deleted, so "
                   + "turning this back on is instant.")
            }

            Section {
                Toggle("Dumb Mode", isOn: $preferences.isDumbMode)
            } footer: {
                Text("Every listing on its own. Discover becomes Sources, a source is a flat "
                   + "list of what it publishes, and Get downloads the listing you tapped with "
                   + "no source, modification or version to choose first.")
            }

            Section {
                Toggle("Unified Install", isOn: $preferences.usesUnifiedInstall)
            } footer: {
                Text("One row per app in the library instead of a downloaded file and a signed "
                   + "copy of it. Get downloads, Install signs and installs.\n\n"
                   + "While this is on, the downloaded file is deleted once an app has been "
                   + "signed from it. Re-signing that app later - when the certificate expires, "
                   + "for instance - means downloading it again.")
            }
        }
        .navigationTitle("Behaviour")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: preferences.usesUnifiedInstall) { isOn in
            // Switched back off while the alert is up: take the offer away
            // with it, rather than leaving an irreversible deletion on screen
            // in service of a mode that is no longer on.
            guard isOn else {
                pendingMerge = nil
                return
            }
            let mergeable = library.mergeableOriginals
            guard !mergeable.isEmpty else { return }
            pendingMerge = (mergeable.count,
                            mergeable.reduce(Int64(0)) { $0 + $1.fileSize })
        }
        .alert("Delete the downloaded originals?",
               isPresented: Binding(get: { pendingMerge != nil },
                                    set: { if !$0 { pendingMerge = nil } })) {
            Button("Keep Them", role: .cancel) { pendingMerge = nil }
            Button("Delete", role: .destructive) {
                library.mergeOriginalsIntoSigned()
                pendingMerge = nil
            }
        } message: {
            if let pendingMerge {
                Text("\(pendingMerge.count) downloaded file\(pendingMerge.count == 1 ? "" : "s") "
                   + "already \(pendingMerge.count == 1 ? "has" : "have") a signed copy, taking up "
                   + "\(ByteCountFormatter.string(fromByteCount: pendingMerge.bytes, countStyle: .file)). "
                   + "Deleting them cannot be undone, and re-signing those apps later means "
                   + "downloading them again. Unified Install works either way - this only frees "
                   + "the space now.")
            }
        }
    }
}
