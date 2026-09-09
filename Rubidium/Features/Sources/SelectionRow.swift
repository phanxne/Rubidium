//
//  SelectionRow.swift
//  Rubidium
//
//  The one row - and the one list - shared by the Get sheet's three choices:
//  Source, Modification, Version.
//
//  Written once rather than three times because the requirement is that the
//  three screens match exactly. Three hand-tuned copies drift the moment one
//  of them is touched; a single row cannot.
//

import SwiftUI

/// One choice in a selection list.
struct SelectionOption: Identifiable, Hashable {

    /// What `onSelect` hands back. A name for sources and mods, a build id for
    /// versions - the caller decides, and maps it back to its own model.
    let id: String
    let name: String
    /// A second line under the name, where there is one worth showing.
    var detail: String?
    /// Whether that second line reads as a warning rather than an aside.
    var detailIsWarning = false
    var iconURL: URL?
    /// Release notes, where the source published any. Non-nil puts an info
    /// button beside the name.
    var info: String?
}

/// A row's worth of one option.
struct SelectionRow: View {

    let option: SelectionOption
    let isSelected: Bool
    /// Presents this option's release notes. Nil where there are none.
    var onInfo: (() -> Void)?

    /// Big enough to read the artwork, small enough that eight rows still fit
    /// in a half-height sheet.
    static let height: CGFloat = 64
    static let iconSize: CGFloat = 40

    /// How far the checkmark sits in from the row's trailing edge. Pinned hard
    /// right it reads as a scrollbar; this pulls it back into the row.
    private static let checkmarkInset: CGFloat = 44

    var body: some View {
        HStack(spacing: 12) {
            RemoteAppIconView(url: option.iconURL, size: Self.iconSize)

            VStack(alignment: .leading, spacing: 2) {
                Text(option.name)
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let detail = option.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(option.detailIsWarning
                                         ? AnyShapeStyle(Color.orange)
                                         : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }

            if let onInfo {
                // A real Button, while the row itself selects through a tap
                // gesture: two Buttons in one List row both fire on iOS 15.
                Button(action: onInfo) {
                    Image(systemName: "info.circle")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            // Reserved whether or not it is drawn, so selecting a row does not
            // shift the one above it.
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .opacity(isSelected ? 1 : 0)
                .frame(width: 18)
                .padding(.trailing, Self.checkmarkInset)
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
    }
}

/// A list of options with a search field pinned to the bottom.
struct SelectionListView: View {

    let title: String
    let options: [SelectionOption]
    let selection: String?
    var searchPrompt: String = "Search"
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var showingInfo: ReleaseNotes?

    private var filtered: [SelectionOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return options }
        return options.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        List(filtered) { option in
            SelectionRow(option: option,
                         isSelected: option.id == selection,
                         onInfo: option.info.map { notes in
                             { showingInfo = ReleaseNotes(title: option.name, body: notes) }
                         })
                .onTapGesture {
                    onSelect(option.id)
                    dismiss()
                }
                // Zeroed vertically: a List pads every row on top of whatever
                // height it is given, so the 64pt above came out at 90.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // Pinned rather than scrolling with the list: the thing a long list
        // needs most is the field that shortens it, and a field that scrolls
        // away is gone exactly when it is wanted.
        .safeAreaInset(edge: .bottom) {
            SearchField(text: $query, prompt: searchPrompt)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassBackground(cornerRadius: 0)
        }
        .sheet(item: $showingInfo) { notes in
            ReleaseNotesSheet(notes: notes)
        }
    }
}

/// One version's release notes, as published by the source.
struct ReleaseNotes: Identifiable {
    let title: String
    let body: String
    var id: String { title + body }
}

private struct ReleaseNotesSheet: View {

    let notes: ReleaseNotes
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            ScrollView {
                Text(notes.body)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle(notes.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.tint(.primary)
                }
            }
        }
        .mediumDetent()
    }
}
