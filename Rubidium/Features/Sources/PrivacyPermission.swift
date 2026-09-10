//
//  PrivacyPermission.swift
//  Rubidium
//
//  Turns a repository's privacy permission key into something readable.
//
//  Sources name these three different ways for the same thing - AltStore's own
//  "LocalNetwork", the raw Info.plist key "NSLocalNetworkUsageDescription",
//  and the bare "localNetwork" - so the key is normalised before anything is
//  looked up, and anything unrecognised is split on its capitals rather than
//  printed raw.
//

import SwiftUI
import UIKit

enum PrivacyPermission {

    /// The permission's own name, without the Info.plist scaffolding.
    private static func normalized(_ key: String) -> String {
        var name = key
        if name.hasPrefix("NS") { name.removeFirst(2) }
        for suffix in ["UsageDescription", "Description", "Usage"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            break
        }
        return name
    }

    /// "LocalNetwork" reads as "Local Network"; an already-spaced name is left
    /// alone.
    static func title(for key: String) -> String {
        let name = normalized(key)
        guard !name.contains(" ") else { return name }

        var words: [String] = []
        var current = ""
        for character in name {
            if character.isUppercase, !current.isEmpty,
               // "FaceID" and "AppleMusic" split on the capital, but a run of
               // capitals - "ID", "NFC" - stays together.
               !(current.count == 1 && current.first?.isUppercase == true) {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: " ")
    }

    /// An SF Symbol for the permission, matched on what the key contains
    /// rather than on an exact spelling, since the same permission arrives
    /// under several names.
    static func symbolName(for key: String) -> String {
        let name = normalized(key).lowercased()

        // Ordered: the first match wins, so the more specific keys have to
        // come before the words they contain. "photolibraryadd" must be
        // matched by "photo" and not by "add".
        let table: [(needle: String, symbol: String)] = [
            ("camera",          "camera.fill"),
            ("microphone",      "mic.fill"),
            ("speechrecognition", "waveform"),
            ("photo",           "photo.fill"),
            ("localnetwork",    "network"),
            ("location",        "location.fill"),
            ("contact",         "person.crop.circle.fill"),
            ("calendar",        "calendar"),
            ("reminder",        "checklist"),
            ("motion",          "figure.walk"),
            ("faceid",          "faceid"),
            ("bluetooth",       "dot.radiowaves.left.and.right"),
            ("siri",            "mic.circle.fill"),
            ("health",          "heart.fill"),
            ("home",            "house.fill"),
            ("music",           "music.note"),
            ("media",           "play.rectangle.fill"),
            ("tracking",        "hand.raised.fill"),
            ("nfc",             "wave.3.right"),
            ("nearby",          "wave.3.right"),
            ("file",            "folder.fill"),
            ("document",        "doc.fill"),
            ("bio",             "touchid"),
            ("network",         "network"),
        ]

        for entry in table where name.contains(entry.needle) {
            return entry.symbol
        }
        return "lock.fill"
    }
}

/// A row of short labels that wraps onto as many lines as it needs.
///
/// SwiftUI has no flow layout before iOS 16's `Layout`, and the deployment
/// target here is 15, so the rows are measured and broken by hand.
struct WrappingChips: View {

    let items: [String]
    var spacing: CGFloat = 6

    /// Roughly what one character of the chip font occupies, plus the chip's
    /// own padding. Estimated rather than measured: a real measurement needs
    /// a `GeometryReader` per chip, and being a few points out only changes
    /// where a line happens to break.
    private func width(of text: String) -> CGFloat {
        CGFloat(text.count) * 6.2 + 20
    }

    private func rows(fitting availableWidth: CGFloat) -> [[String]] {
        var rows: [[String]] = [[]]
        var remaining = availableWidth

        for item in items {
            let itemWidth = min(width(of: item), availableWidth)
            if itemWidth > remaining, !rows[rows.count - 1].isEmpty {
                rows.append([item])
                remaining = availableWidth - itemWidth - spacing
            } else {
                rows[rows.count - 1].append(item)
                remaining -= itemWidth + spacing
            }
        }
        return rows
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(Array(rows(fitting: proxy.size.width).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: spacing) {
                        ForEach(row, id: \.self) { item in
                            chip(item)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A GeometryReader fills whatever it is given and reports nothing back,
        // so the height it should occupy has to be worked out here.
        .frame(height: estimatedHeight)
    }

    /// Assumes the common case of a full-width section with 32pt of margins.
    private var estimatedHeight: CGFloat {
        let available = UIScreen.main.bounds.width - 32
        let lines = max(rows(fitting: available).count, 1)
        return CGFloat(lines) * 24 + CGFloat(lines - 1) * spacing
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(Color(.tertiarySystemFill))
            )
    }
}
