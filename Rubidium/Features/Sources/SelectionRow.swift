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
    /// Extra text the list's search also matches, beyond the name - a
    /// developer, a description - without any of it being shown on the row.
    var searchText: String?
    /// A quiet line directly under the name, for what tells apart rows whose
    /// names are the same.
    var caption: String?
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
///
/// A real `Button`, so VoiceOver announces it as one and the system draws its
/// press state. Where the option has release notes, the info button is its
/// sibling rather than nested inside it: two buttons in one List row fire
/// together on iOS 15 unless each has an explicit style, and a button inside a
/// button is not a layout the system supports.
struct SelectionRow: View {

    let option: SelectionOption
    let isSelected: Bool
    /// Whether the row leads with artwork. Off for lists where no option has
    /// any - version numbers all belong to the same app, so an icon column
    /// there is the same picture repeated down the screen.
    var showsIcon = true
    /// Body for a name or a version; smaller for lists whose names are
    /// sentences a publisher wrote.
    var nameFont: Font = .body
    /// 36 for the small artwork in a source list; larger where the icon is the
    /// thing being chosen between.
    var iconSize: CGFloat = 36
    let onSelect: () -> Void
    /// Presents this option's release notes. Nil where there are none.
    var onInfo: (() -> Void)?


    var body: some View {
        if let onInfo {
            // The chosen row ends with a checkmark at the far edge and the info
            // button just inside it; every other row ends with the info button
            // at the far edge. So the info button is not in one column - it
            // shifts left on the row that is selected, by design.
            HStack(spacing: 0) {
                selectButton(showsCheckmark: false)
                Button(action: onInfo) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        // A symbol drawn by the list's own metrics would be
                        // the glyph alone, well under the 44pt minimum.
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Details")

                if isSelected {
                    Button(action: onSelect) {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 28, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The select button beside the title already says it.
                    .accessibilityHidden(true)
                }
            }
        } else {
            selectButton(showsCheckmark: true)
        }
    }

    private func selectButton(showsCheckmark: Bool) -> some View {
        Button(action: onSelect) {
            HStack(spacing: 14) {
                if showsIcon {
                    RemoteAppIconView(url: option.iconURL, size: iconSize)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(option.name)
                        .font(nameFont)
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                    if let caption = option.caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let detail = option.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(option.detailIsWarning
                                             ? AnyShapeStyle(Color.orange)
                                             : AnyShapeStyle(.secondary))
                    }
                }

                Spacer(minLength: 8)

                // Drawn only when selected: with nothing beside it there is no
                // neighbour to shift, so no space needs reserving.
                if showsCheckmark, isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        // Plain, in every row. The default style in a List tints the whole
        // label with the accent colour, which turned every row without an info
        // button red - a list of versions in the accent, unreadable on the
        // sheet's glass - and is not what a selection row looks like anywhere
        // else in the system. Explicit foreground styles on the text do not
        // win against it.
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One way of ordering a selection list.
///
/// The comparator comes from the caller because the list itself only holds
/// names: the caller is the one that still knows a row's version number and
/// publish date, so it is the only thing that can order by them.
struct SelectionSort: Identifiable {
    let id: String
    let name: String
    let areInIncreasingOrder: (SelectionOption, SelectionOption) -> Bool
}

/// A list of options with the system's search field.
///
/// The prompt is always "Search": naming the column instead - "Mod",
/// "Version" - reads as a label for what is in the field rather than what it
/// does.
struct SelectionListView: View {

    let title: String
    let options: [SelectionOption]
    let selection: String?
    /// See `SelectionRow.showsIcon`.
    var showsIcons = true
    /// See `SelectionRow.nameFont`.
    var nameFont: Font = .body
    /// See `SelectionRow.iconSize`.
    var iconSize: CGFloat = 36
    /// A page for one option, in place of the plain-text notes. When it is set
    /// every row gets an info button that opens it.
    var detail: ((SelectionOption) -> AnyView)?
    /// Orderings offered from the navigation bar. Empty hides the button, and
    /// the first entry is the default.
    var sorts: [SelectionSort] = []
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sortID: String?
    @State private var showingInfo: ReleaseNotes?
    @State private var showingDetail: SelectionOption?
    /// The options as they were when this list opened.
    ///
    /// Builds are still being read while somebody scrolls this, and every one
    /// that lands can regroup the mods - so a live list reorders under the
    /// finger and the row about to be tapped is a different row. What the list
    /// shows is fixed on open; the sheet behind it keeps updating, and the next
    /// open has the rest.
    @State private var frozen: [SelectionOption]?

    private var current: [SelectionOption] { frozen ?? options }

    private var activeSort: SelectionSort? {
        sorts.first { $0.id == sortID } ?? sorts.first
    }

    private var filtered: [SelectionOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = trimmed.isEmpty
            ? current
            : current.filter {
                $0.name.localizedCaseInsensitiveContains(trimmed)
                    || ($0.searchText ?? "").localizedCaseInsensitiveContains(trimmed)
            }
        guard let activeSort else { return matching }
        return matching.sorted(by: activeSort.areInIncreasingOrder)
    }

    var body: some View {
        List(filtered) { option in
            SelectionRow(option: option,
                         isSelected: option.id == selection,
                         showsIcon: showsIcons,
                         nameFont: nameFont,
                         iconSize: iconSize,
                         onSelect: {
                             onSelect(option.id)
                             dismiss()
                         },
                         onInfo: infoAction(for: option))
                // The info button is a 44pt target, and a List adds its own
                // vertical padding on top of whatever height a row has, so
                // rows with one came out near 74pt against 44pt for rows
                // without. Trimmed rather than removed: with none at all the
                // text sat flush against the separators, which is what made
                // these rows look crammed.
                .listRowInsets(infoAction(for: option) == nil
                               ? nil
                               : EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 12))
        }
        .listStyle(.insetGrouped)
        .hiddenScrollIndicators()
        .onAppear { if frozen == nil { frozen = options } }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sortButton }
        .systemSearch(text: $query)
        .sheet(item: $showingInfo) { notes in
            ReleaseNotesSheet(notes: notes)
        }
        .sheet(item: $showingDetail) { option in
            detail?(option)
        }
    }

    /// What the info button does for this row, or nil where there is none.
    private func infoAction(for option: SelectionOption) -> (() -> Void)? {
        if detail != nil {
            return { showingDetail = option }
        }
        return option.info.map { notes in
            { showingInfo = ReleaseNotes(title: option.name, body: notes) }
        }
    }

    @ToolbarContentBuilder
    private var sortButton: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if !sorts.isEmpty {
                Menu {
                    // A Picker rather than plain buttons, so the menu carries
                    // the checkmark that says which ordering is on.
                    Picker("Sort", selection: Binding(get: { activeSort?.id ?? "" },
                                                      set: { sortID = $0 })) {
                        ForEach(sorts) { sort in
                            Text(sort.name).tag(sort.id)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .tint(.primary)
                .accessibilityLabel("Sort")
            }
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
