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
    /// Whether the row leads with artwork. Off for lists where no option has
    /// any - version numbers all belong to the same app, so an icon column
    /// there is the same picture repeated down the screen.
    var showsIcon = true
    /// Presents this option's release notes. Nil where there are none.
    var onInfo: (() -> Void)?

    /// Big enough to read the artwork, small enough that ten rows still fit
    /// in a half-height sheet.
    static let height: CGFloat = 56
    static let iconSize: CGFloat = 36

    /// How far the checkmark sits in from the row's trailing edge. Enough to
    /// clear the scroll indicator's track and no more - further in than this
    /// and it stops reading as the right-hand edge of the row at all.
    private static let checkmarkInset: CGFloat = 4

    var body: some View {
        HStack(spacing: 12) {
            if showsIcon {
                RemoteAppIconView(url: option.iconURL, size: Self.iconSize)
            }

            VStack(alignment: .leading, spacing: 2) {
                // Body, not a title. These rows are one line of a list the
                // reader scans, not headings - and at title size a mod name
                // long enough to matter truncates before it has said which
                // mod it is.
                Text(option.name)
                    .font(.body)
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
                .accessibilityLabel("Details")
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

/// A list of options with a search field floating over its bottom edge.
struct SelectionListView: View {

    let title: String
    let options: [SelectionOption]
    let selection: String?
    /// Always "Search". Naming the column instead - "Mod", "Version" - reads
    /// as a label for what is in the field rather than what it does.
    private let searchPrompt = "Search"
    /// See `SelectionRow.showsIcon`.
    var showsIcons = true
    /// Orderings offered from the navigation bar. Empty hides the button, and
    /// the first entry is the default.
    var sorts: [SelectionSort] = []
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sortID: String?
    @State private var showingInfo: ReleaseNotes?

    private var activeSort: SelectionSort? {
        sorts.first { $0.id == sortID } ?? sorts.first
    }

    private var filtered: [SelectionOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = trimmed.isEmpty
            ? options
            : options.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        guard let activeSort else { return matching }
        return matching.sorted(by: activeSort.areInIncreasingOrder)
    }

    var body: some View {
        List(filtered) { option in
            SelectionRow(option: option,
                         isSelected: option.id == selection,
                         showsIcon: showsIcons,
                         onInfo: option.info.map { notes in
                             { showingInfo = ReleaseNotes(title: option.name, body: notes) }
                         })
                .onTapGesture {
                    onSelect(option.id)
                    dismiss()
                }
                // Zeroed vertically: a List pads every row on top of whatever
                // height it is given, so the 56pt above came out at 82.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                // Both backgrounds off, so the sheet's own glass is what these
                // rows sit on. A list inside a glass sheet otherwise paints a
                // flat grey over it.
                .listRowBackground(Color.clear)
                .hiddenRowSeparator()
        }
        .listStyle(.plain)
        .clearListBackground()
        .hiddenScrollIndicators()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sortButton }
        // Pinned rather than scrolling with the list: the thing a long list
        // needs most is the field that shortens it, and a field that scrolls
        // away is gone exactly when it is wanted. It sits on the bottom edge,
        // where Settings puts its own, rather than floating clear of it.
        .safeAreaInset(edge: .bottom) {
            SearchField(text: $query, prompt: searchPrompt, floating: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
        }
        .sheet(item: $showingInfo) { notes in
            ReleaseNotesSheet(notes: notes)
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
