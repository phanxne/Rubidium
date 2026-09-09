//
//  AppRow.swift
//  Rubidium
//
//  One app in a list: search results, a category, a repository's contents.
//
//  The subtitle is the App Store category and nothing else - deliberately the
//  same line everywhere the row appears. It used to carry developer, version
//  and repository name, which reads as detail but is not: the developer of a
//  mod is a handle, the version belongs to whichever of dozens of listings
//  happened to sort first, and the repository is a fact about plumbing. None
//  of the three helps someone decide whether to open the app, and all three
//  change depending on which listing the dedupe happened to keep, so the same
//  app looked like a different app in two lists. Category is stable, true of
//  the app rather than of a build of it, and is what the App Store shows.
//

import SwiftUI

struct AppRow: View {

    let browseApp: BrowseApp

    @EnvironmentObject private var categories: AppCategoryStore

    private var app: AltApp { browseApp.app }

    var body: some View {
        HStack(spacing: 18) {
            RemoteAppIconView(url: categories.iconURL(for: app), size: 56)

            VStack(alignment: .leading, spacing: 2) {
                Text(categories.displayName(for: app))
                    .font(.headline)
                    .lineLimit(1)

                // `category(for:)` already falls back to "Other" when the app
                // has no App Store listing to read a genre from.
                Text(categories.category(for: app))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 2)

            Spacer(minLength: 2)

            AppGetButton(browseApp: browseApp)
        }
        .padding(.vertical, 3)
    }
}
