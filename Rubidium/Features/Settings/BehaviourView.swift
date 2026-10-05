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
    @EnvironmentObject private var installed: InstalledStore

    /// How many originals a merge would delete, how much that frees, and how
    /// many of them an installed app would have re-signed from. Non-nil while
    /// the confirmation is up.
    @State private var pendingMerge: (count: Int, bytes: Int64, inUse: Int)?

    var body: some View {
        List {
            Section {
                Toggle("Disable App Store Info", isOn: $preferences.disablesAppStoreInfo)
            } footer: {
                Text("Stops every lookup against Apple: names, icons, categories, ratings "
                   + "and charts. Apps are called what their repository calls them and "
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
                   + "copy of it. Get downloads, Install signs and installs.")
            }

            Section {
                Toggle("Keep Originals for Re-signing", isOn: $preferences.keepsOriginals)
            } footer: {
                Text("Certificates expire, and re-signing an app needs the file it was built "
                   + "from. Keeping it means a re-sign is local and takes seconds; without it, "
                   + "every expiry means downloading every app again - and a modded build the "
                   + "repository has since dropped cannot be downloaded at all.\n\n"
                   + "Turn this off to trade that for disk space.")
            }

            Section {
                Toggle("Re-sign in the Background", isOn: $preferences.stagesInBackground)
            } footer: {
                Text("When a certificate is close to expiring and a healthy one is available, "
                   + "Rubidium re-signs the affected apps on its own and tells you when they "
                   + "are ready - so all that is left is confirming each install.\n\n"
                   + "It signs only apps whose original it still has, and only while the "
                   + "phone is unlocked: the signing key is deliberately unreadable to a "
                   + "locked device, so this cannot run overnight. Anything it could not do "
                   + "is handled in the queue as usual.")
            }

            Section {
                Toggle("Read Inside Builds", isOn: $preferences.inspectsBuilds)
            } footer: {
                Text("A repository can publish a hundred builds of one app under the same "
                   + "name, so what a build is called says little about what it is. With this "
                   + "on, the Get sheet looks at the tweaks actually inside each build and "
                   + "groups them by that.\n\n"
                   + "It reads about 2% of each build - 2 MB for YouTube, far less for most "
                   + "apps - once, then remembers. It waits on cellular and Low Data Mode, and "
                   + "a host that does not allow partial downloads is left unread.")
            }

            Section {
                Toggle("Haptics", isOn: $preferences.playsHaptics)
            } footer: {
                Text("A tap when an install finishes, and a different one when it fails. "
                   + "Nothing else plays one - an install takes long enough that the phone "
                   + "is usually face down by the time it lands, which is the only reason "
                   + "this is worth having.")
            }
        }
        .navigationTitle("Behaviour")
        .navigationBarTitleDisplayMode(.inline)
        // Offered when originals stop being kept, not when the list folds:
        // this is the setting whose whole point is the disk, so it is the one
        // that should offer to reclaim what is already there.
        .onChange(of: preferences.keepsOriginals) { keeps in
            // Switched back on while the alert is up: take the offer away with
            // it, rather than leaving an irreversible deletion on screen in
            // service of a setting that no longer applies.
            guard !keeps else {
                pendingMerge = nil
                return
            }
            let mergeable = library.mergeableOriginals
            guard !mergeable.isEmpty else { return }
            // The ones an installed app still points at are the expensive
            // half - those are the re-signs that turn into re-downloads - so
            // they are counted separately rather than folded into a total.
            let spare = Set(library.originalsNotNeeded(by: installed.apps).map(\.id))
            pendingMerge = (mergeable.count,
                            mergeable.reduce(Int64(0)) { $0 + $1.fileSize },
                            mergeable.filter { !spare.contains($0.id) }.count)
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
                Text(Self.mergeMessage(pendingMerge))
            }
        }
    }

    /// Split out of the alert because the whole string in one expression is
    /// past what the type checker will chew through.
    private static func mergeMessage(_ merge: (count: Int, bytes: Int64, inUse: Int)) -> String {
        let files = merge.count == 1 ? "1 downloaded file already has" : "\(merge.count) downloaded files already have"
        let size = ByteCountFormatter.string(fromByteCount: merge.bytes, countStyle: .file)

        let inUse: String
        switch merge.inUse {
        case 0:
            inUse = ""
        case 1:
            inUse = "One belongs to an installed app, so that app has to be downloaded again "
                  + "when its certificate expires. "
        default:
            inUse = "\(merge.inUse) belong to installed apps, so those apps have to be "
                  + "downloaded again when their certificates expire. "
        }

        return "\(files) a signed copy, taking up \(size). Deleting them cannot be undone. "
             + inUse
             + "The setting applies to future signatures either way - this only clears what is "
             + "already on disk."
    }
}
