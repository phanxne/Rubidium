//
//  PagedRail.swift
//  Rubidium
//
//  The App Store's horizontal rail: rows stacked three to a column, and a
//  swipe that lands on whole columns instead of drifting between them.
//
//  Backed by a real `UIScrollView` rather than a SwiftUI `DragGesture`, and
//  that is the whole point of this file.
//
//  Three attempts preceded it. A plain `ScrollView` stops wherever momentum
//  runs out, so a rail routinely rested with a column split down the middle.
//  `.scrollTargetBehavior(.viewAligned)` fixes that in one line and is iOS 17,
//  against a deployment target of 15. So the paging was hand-rolled on a
//  `DragGesture`, and that is where it went wrong:
//
//  A gesture has to decide, from the drag alone, whether the finger meant to
//  page this rail or scroll the page behind it. The implementation read the
//  cumulative translation at the first callback and compared width to height.
//  But `minimumDistance: 12` means that first callback arrives only after 12
//  points of travel, and a thumb does not travel in a straight line for its
//  first 12 points - it arcs. So the comparison was close to a coin flip, and
//  the rail claimed a good share of drags that were meant for the page. Worse,
//  `.simultaneousGesture` meant the rail and the enclosing scroll view both
//  acted on the same drag, so the two fought over one finger.
//
//  None of that is arbitration this code should be doing. Two nested scroll
//  views with perpendicular axes is the oldest layout on the platform, and
//  UIKit resolves it below the gesture layer: an inner scroll view whose
//  content is exactly as tall as its bounds cannot scroll vertically, so its
//  pan recogniser declines a vertical drag and the parent takes it, at the
//  recogniser level, on the first touch - no threshold, no guess, no arc to
//  misread. `isDirectionalLockEnabled` holds the axis for the rest of the
//  drag.
//
//  It also deletes a bug of its own. A SwiftUI `Button` inside a simultaneous
//  drag still fires on touch-up, so swiping across a row of Get buttons paged
//  the rail *and* opened a download sheet; a shared `RailPagingState` flag
//  existed purely so those buttons could find out that their touch was really
//  a swipe. `UIScrollView` cancels content touches when a drag begins, which
//  is what that flag was imitating, so it is gone.
//

import SwiftUI
import UIKit

struct PagedRail<Item: Identifiable, RowContent: View>: View {

    let items: [Item]
    /// How many rows stack vertically in one column before the next begins.
    var rowsPerColumn: Int = 3
    /// How much of the next column stays visible, which is what tells the user
    /// the rail scrolls at all. A sliver is enough to say so; more than that
    /// is width taken off every card on the page to say it twice.
    var peek: CGFloat = 8
    var horizontalPadding: CGFloat = 20
    var columnSpacing: CGFloat = 14
    var rowSpacing: CGFloat = 14
    /// How tall one row is. Fixed rather than measured, because the rail has
    /// to give the scroll view a height before its content exists.
    var rowHeight: CGFloat = 56
    /// Draws the App Store's hairline between stacked rows, inset by this much
    /// from the leading edge so it starts under the text rather than the icon.
    var separatorInset: CGFloat?

    @ViewBuilder var row: (Item) -> RowContent

    // The rows hosted by the pre-iOS 17 rail live in a `UIHostingController`
    // that is not part of this view's hierarchy, so nothing is inherited
    // across it: not the environment objects the rows read (`AppGetButton`,
    // `ModPickerSheet`), and not the accent. Reading a missing environment
    // object is a fatal error, so they are taken here and handed back in.
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var preferences: Preferences
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var installChoices: InstallChoiceStore
    @EnvironmentObject private var categories: AppCategoryStore
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Derived from `items` on every pass rather than held.
    ///
    /// Columns used to be cached in `@State` and rebuilt when the list of ids
    /// changed. Ids are stable across a repository refresh, so a listing whose
    /// version or download URL changed kept its id, the cache kept the old
    /// copy, and Get downloaded a build the repo had already replaced. Rails
    /// are handed fixed-size windows onto the feed (`prefix(15)`, `prefix(9)`),
    /// so re-slicing here is a handful of array copies, not the whole
    /// catalogue.
    private func makeColumns() -> [[Item]] {
        stride(from: 0, to: items.count, by: rowsPerColumn).map {
            Array(items[$0..<min($0 + rowsPerColumn, items.count)])
        }
    }

    var body: some View {
        let columns = makeColumns()
        return Group {
            if typeSize.isAccessibilitySize && rowsPerColumn > 1 {
                accessibleColumn(columns.first ?? [])
            } else if #available(iOS 17.0, *) {
                nativeRail(columns)
                    .frame(height: railHeight)
            } else {
                legacyRail(columns)
                    .frame(height: railHeight)
            }
        }
    }

    /// At the accessibility sizes a row no longer fits the fixed height the
    /// rail pages on - names were cut to a few letters and each row's text
    /// ran into the row below - and a column of stacked rows would be taller
    /// than the screen. So the first column is shown as a plain list, each
    /// row as tall as its text needs, and the section's See All has the rest.
    private func accessibleColumn(_ column: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(column) { item in
                row(item)
                    .padding(.vertical, 12)
                    .overlay(alignment: .bottom) {
                        if separatorInset != nil, item.id != column.last?.id {
                            Divider()
                        }
                    }
            }
        }
        .padding(.horizontal, horizontalPadding)
    }

    /// One column of stacked rows, with the App Store's hairline between them.
    private func columnView(_ column: [Item]) -> some View {
        VStack(spacing: rowSpacing) {
            ForEach(column) { item in
                row(item)
                    .frame(height: rowHeight)
                    .overlay(alignment: .bottom) {
                        if let separatorInset, item.id != column.last?.id {
                            Divider().padding(.leading, separatorInset)
                        }
                    }
            }
            // Short final columns would otherwise centre their rows against
            // the taller ones beside them.
            if column.count < rowsPerColumn {
                Spacer(minLength: 0)
            }
        }
    }

    /// iOS 17+: the system's own carousel - a `ScrollView` whose
    /// `viewAligned` target behaviour snaps to whole columns. This is the
    /// engine the App Store's shelves run on, and because it is a real
    /// `ScrollView` nested in another, UIKit arbitrates the two axes below the
    /// gesture layer exactly as it does everywhere else on the platform.
    @available(iOS 17.0, *)
    private func nativeRail(_ columns: [[Item]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: columnSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    columnView(column)
                        .containerRelativeFrame(.horizontal) { width, _ in
                            max(width - peek, 1)
                        }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
    }

    /// Below iOS 17 there is no `viewAligned`, so the paging is a `UIScrollView`
    /// - see the note at the top of this file.
    private func legacyRail(_ columns: [[Item]]) -> some View {
        GeometryReader { proxy in
            let columnWidth = max(proxy.size.width - horizontalPadding * 2 - peek, 1)

            PagingScrollView(pageStride: columnWidth + columnSpacing,
                             contentInset: horizontalPadding,
                             contentWidth: contentWidth(columns: columns, columnWidth: columnWidth),
                             height: railHeight) {
                HStack(alignment: .top, spacing: columnSpacing) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        columnView(column)
                            .frame(width: columnWidth, alignment: .top)
                    }
                }
                .frame(height: railHeight, alignment: .top)
                .environmentObject(theme)
                .environmentObject(preferences)
                .environmentObject(library)
                .environmentObject(downloader)
                .environmentObject(sources)
                .environmentObject(installChoices)
                .environmentObject(categories)
                .environment(\.themeAccent, themeAccent)
                .environment(\.colorScheme, colorScheme)
                .tint(themeAccent)
            }
        }
    }

    private func contentWidth(columns: [[Item]], columnWidth: CGFloat) -> CGFloat {
        guard !columns.isEmpty else { return 0 }
        return CGFloat(columns.count) * columnWidth
            + CGFloat(columns.count - 1) * columnSpacing
    }

    private var railHeight: CGFloat {
        CGFloat(rowsPerColumn) * rowHeight
            + CGFloat(rowsPerColumn - 1) * rowSpacing
    }
}

// MARK: - The scroll view itself

/// A horizontal `UIScrollView` that comes to rest on whole pages.
///
/// Not `isPagingEnabled`, which pages by the scroll view's own width and so
/// would skip the peek and the inset. The stop is chosen in
/// `scrollViewWillEndDragging` instead, from the point momentum was heading
/// for - which is what makes a short fast flick and a long slow drag both
/// advance exactly one column.
private struct PagingScrollView<Content: View>: UIViewRepresentable {

    /// Distance from one column's leading edge to the next.
    let pageStride: CGFloat
    /// Inset on both ends, so the first and last columns sit against the
    /// page's margin rather than the screen edge.
    let contentInset: CGFloat
    let contentWidth: CGFloat
    let height: CGFloat
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(pageStride: pageStride, hosting: UIHostingController(rootView: content()))
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        // Holds the axis for the rest of a drag once UIKit has picked one, so
        // a diagonal finger cannot drift the rail sideways mid-scroll.
        scrollView.isDirectionalLockEnabled = true
        scrollView.alwaysBounceHorizontal = true
        // Never vertically: the content is exactly as tall as the bounds, and
        // this is what makes the recogniser decline a vertical drag and hand
        // it to the page behind.
        scrollView.alwaysBounceVertical = false
        // Comes to rest quickly, which is what a column-sized page wants -
        // the default rate overshoots several columns on a firm flick.
        scrollView.decelerationRate = .fast
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = .clear
        // Taps reach the rows immediately, and a drag still cancels them - the
        // pair of these is what makes a Get button work without firing at the
        // end of a swipe across it.
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true

        let hosted = context.coordinator.hosting.view!
        hosted.backgroundColor = .clear
        scrollView.addSubview(hosted)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.pageStride = pageStride
        context.coordinator.hosting.rootView = content()

        scrollView.contentInset = UIEdgeInsets(top: 0, left: contentInset,
                                               bottom: 0, right: contentInset)
        scrollView.contentSize = CGSize(width: contentWidth, height: height)
        context.coordinator.hosting.view.frame = CGRect(x: 0, y: 0,
                                                        width: contentWidth, height: height)

        // A left content inset moves where the content *can* be scrolled to,
        // not where it starts: without this the first column sits flush
        // against the screen edge and the inset only shows up as slack the
        // user can drag into. Once only - doing it on every update would drag
        // the rail back to its first column whenever the catalogue re-sorted.
        if !context.coordinator.didSetInitialOffset, contentWidth > 0 {
            context.coordinator.didSetInitialOffset = true
            scrollView.contentOffset = CGPoint(x: -contentInset, y: 0)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {

        var pageStride: CGFloat
        let hosting: UIHostingController<Content>
        var didSetInitialOffset = false

        init(pageStride: CGFloat, hosting: UIHostingController<Content>) {
            self.pageStride = pageStride
            self.hosting = hosting
            super.init()

            // A hosting controller with no parent still claims the window's
            // safe area, which on a rail shows up as unexplained top padding.
            if #available(iOS 16.4, *) {
                hosting.safeAreaRegions = []
            }
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView,
                                       withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard pageStride > 1 else { return }

            let origin = -scrollView.contentInset.left
            // Where momentum was going, not where the finger stopped: a flick
            // that travelled a third of a column still means "next column".
            let predicted = targetContentOffset.pointee.x - origin
            var page = (predicted / pageStride).rounded()

            // A deliberate flick that would otherwise round back to where it
            // started still advances one column.
            if abs(velocity.x) > 0.2 {
                let current = ((scrollView.contentOffset.x - origin) / pageStride).rounded()
                if page == current {
                    page = velocity.x > 0 ? current + 1 : current - 1
                }
            }

            let lastPage = max((scrollView.contentSize.width / pageStride).rounded(.up) - 1, 0)
            page = min(max(page, 0), lastPage)
            targetContentOffset.pointee.x = origin + page * pageStride
        }
    }
}
