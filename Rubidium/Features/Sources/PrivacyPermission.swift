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

    /// One pill.
    struct Item: Hashable {
        let text: String
        /// Drawn ahead of the text where there is one. Privacy permissions
        /// have a symbol each; a raw entitlement key does not.
        var symbol: String?
        /// Raw identifiers read as identifiers; plain English does not.
        var monospaced = false
    }

    let items: [Item]
    var spacing: CGFloat = 6

    init(items: [Item], spacing: CGFloat = 6) {
        self.items = items
        self.spacing = spacing
    }

    init(items: [String], spacing: CGFloat = 6) {
        self.init(items: items.map { Item(text: $0, monospaced: true) }, spacing: spacing)
    }

    /// Roughly what one character of the chip font occupies, plus the chip's
    /// own padding. Estimated rather than measured: a real measurement needs
    /// a `GeometryReader` per chip, and being a few points out only changes
    /// where a line happens to break.
    private func width(of item: Item) -> CGFloat {
        CGFloat(item.text.count) * 6.5 + 24 + (item.symbol == nil ? 0 : 18)
    }

    private func rows(fitting availableWidth: CGFloat) -> [[Item]] {
        guard availableWidth > 0 else { return [uniqueItems] }
        var rows: [[Item]] = [[]]
        var remaining = availableWidth

        for item in uniqueItems {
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

    /// The width this view is actually laid out in, measured rather than
    /// assumed: in Split View, Slide Over or a narrow column it is well under
    /// the screen width, and rows broken for the wrong width overflow.
    @State private var measuredWidth: CGFloat = 0

    /// Repeated texts would give repeated `ForEach` ids.
    private var uniqueItems: [Item] {
        var seen = Set<Item>()
        return items.filter { seen.insert($0).inserted }
    }

    var body: some View {
        // Sized by its own content, so the height always matches the rows
        // broken for the measured width. Before the first measurement there
        // is nothing to break against, so one row per chip is never wrong
        // for long: the preference fires on the first layout pass.
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(rows(fitting: measuredWidth).enumerated()), id: \.offset) { _, row in
                HStack(spacing: spacing) {
                    ForEach(row, id: \.self) { item in
                        chip(item)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: WrappingChipsWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(WrappingChipsWidthKey.self) { width in
            if abs(width - measuredWidth) > 0.5 { measuredWidth = width }
        }
    }

    private func chip(_ item: Item) -> some View {
        HStack(spacing: 4) {
            if let symbol = item.symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            Text(item.text)
                .font(item.monospaced ? .caption2.monospaced() : .caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color(.tertiarySystemFill))
        )
    }
}

private struct WrappingChipsWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
