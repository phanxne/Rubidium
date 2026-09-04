//
//  UpdateRow.swift
//  Rubidium
//
//  The row and button for one pending update, on the Installed tab.
//
//  An update belongs next to what it updates: this is the list of what is on
//  the device, and an update is a statement about one of these entries, not a
//  thing to discover.
//

import SwiftUI

/// Shows the move an update represents rather than just the new number,
/// because here an update is a re-sign and a re-install, not a background
/// task - the user is deciding whether it is worth doing.
///
/// Split from its button so the two can do different things: the description
/// pushes the repository listing, the button starts the update. A button
/// nested inside a NavigationLink's label would let the link swallow its taps.
struct UpdateAppRowContent: View {

    let update: AvailableUpdate
    let title: String

    @EnvironmentObject private var categories: AppCategoryStore

    var body: some View {
        HStack(spacing: 12) {
            // Icon only, not the title above: an icon carries no identity the
            // way a name does, so real App Store artwork is safe to show here
            // even though `title` deliberately stays the mod's own installed
            // name.
            RemoteAppIconView(url: categories.iconURL(for: update.build.app), size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let installed = update.installedVersion {
                        Text(installed)
                            .strikethrough()
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                    }
                    Text(update.newVersion.displayVersion)
                        .foregroundStyle(.primary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// The update button's three states. Downloading is its own state rather than
/// a spinner over the button because the download is the slow, failable half
/// of an update and hiding it would look like nothing happened.
struct UpdateActionButton: View {

    enum State {
        case idle
        case downloading(Double)
        case preparing
    }

    let state: State
    let action: () -> Void

    var body: some View {
        switch state {
        case .downloading(let fraction):
            ProgressView(value: fraction)
                .frame(width: 68)
        case .preparing:
            ProgressView()
                .frame(width: 68)
        case .idle:
            Button(action: action) {
                Text("UPDATE")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.tint))
            }
            .buttonStyle(.plain)
        }
    }
}
