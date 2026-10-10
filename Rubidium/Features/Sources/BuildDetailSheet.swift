//
//  BuildDetailSheet.swift
//  Rubidium
//
//  Everything a source says about one build, on one page.
//
//  The Builds list shows only a name and an icon, because ten rows of facts is a
//  wall. This is where the facts are, for the one build somebody asks about: who
//  made it, how big it is, when it was published, what it needs, and the full
//  text of what the publisher wrote - which the list can only show the first
//  line of.
//
//  Every field here is one the repository format defines, so a source that
//  leaves one out simply has no row for it.
//

import SwiftUI

struct BuildDetailSheet: View {

    let build: ModBuild

    @Environment(\.dismiss) private var dismiss

    private var app: AltApp { build.listing.app }
    private var version: AltAppVersion { build.version }

    var body: some View {
        NavStack {
            List {
                Section {
                    header
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }

                if !build.isCompatible {
                    Section {
                        Label(incompatibility, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    FactRow(title: "Version", value: version.displayVersion)
                    FactRow(title: "Size", value: version.formattedSize)
                    if let date = version.date {
                        FactRow(title: "Published", value: date.formatted(date: .long, time: .omitted))
                    }
                    if let developer = app.developerName, !developer.isEmpty {
                        FactRow(title: "Developer", value: developer)
                    }
                    if let minimum = version.minOSVersion, !minimum.isEmpty {
                        FactRow(title: "Requires", value: "iOS \(minimum) or later")
                    }
                    if let maximum = version.maxOSVersion, !maximum.isEmpty {
                        FactRow(title: "Up to", value: "iOS \(maximum)")
                    }
                    FactRow(title: "Source", value: build.listing.sourceName)
                    FactRow(title: "Bundle ID", value: app.bundleIdentifier, monospaced: true)
                    if let hash = version.sha256, !hash.isEmpty {
                        FactRow(title: "SHA-256", value: hash, monospaced: true)
                    }
                }

                // Both fields exist in the format, and plenty of sources put the
                // same text in each. Showing it twice is noise, so when they
                // match it appears once.
                let notes = text(version.localizedDescription)
                let about = text(app.localizedDescription)
                if let notes, notes == about {
                    Section("Description") { Text(notes) }
                } else {
                    if let notes { Section("What's New") { Text(notes) } }
                    if let about { Section("About") { Text(about) } }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .tint(.primary)
                }
            }
        }
        .expandableDetents()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            RemoteAppIconView(url: app.iconURL, size: 84)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(3)
                if let subtitle = text(app.subtitle) {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let developer = app.developerName, !developer.isEmpty {
                    Text(developer)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var incompatibility: String {
        if let minimum = version.minOSVersion, !minimum.isEmpty {
            return "Needs iOS \(minimum) or later. This device cannot run it."
        }
        return "This build is not compatible with this device."
    }

    /// Text that has something in it, or nothing - so an empty field has no row.
    private func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// A label on the left and a value on the right, in the system's own colours.
///
/// `LabeledContent` is exactly this and is iOS 16; this is the same layout for
/// the iOS 15 floor.
private struct FactRow: View {

    let title: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}
