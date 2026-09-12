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
                   + "copy of it. Get downloads, Install signs and installs.")
            }
        }
        .navigationTitle("Behaviour")
        .navigationBarTitleDisplayMode(.inline)
    }
}
