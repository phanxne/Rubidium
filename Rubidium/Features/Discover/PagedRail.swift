//
//  PagedRail.swift
//  Rubidium
//
//  The App Store's horizontal rail: rows stacked three to a column, and a
//  swipe that lands on whole columns instead of drifting between them.
//
//  Hand-rolled because the one-line version of this - .scrollTargetBehavior
//  (.viewAligned) - is iOS 17, and this app supports iOS 15. A plain
//  ScrollView is the other option and it is what this replaces: it stops
//  wherever momentum happens to run out, so a rail routinely came to rest with
//  a column split down the middle of the screen.
//

import SwiftUI

/// Whether a rail is in the middle of a page swipe.
///
/// A rail's drag runs *simultaneously* with the gestures of the rows it
/// carries - it has to, or the page behind the rail could never be scrolled -
/// and a SwiftUI Button inside a simultaneous drag still fires on touch-up
/// even when the finger travelled a third of the screen first. So a swipe
/// across a row of Get buttons paged the rail and opened a download sheet.
/// This is how those buttons find out that the touch they are about to act on
/// was really a page swipe.
///
/// Read and written only from gesture callbacks and button actions, which all
/// run on the main thread.
final class RailPagingState {

    static let shared = RailPagingState()
    private init() {}

    /// True from the moment a drag commits to the horizontal axis until one
    /// runloop turn after it ends - long enough to outlive the touch-up that
    /// the buttons underneath are about to act on.
    var isPaging = false
}

struct PagedRail<Item: Identifiable, RowContent: View>: View {

    let items: [Item]
    /// How many rows stack vertically in one column before the next begins.
    var rowsPerColumn: Int = 3
    /// How much of the next column stays visible, which is what tells the user
    /// the rail scrolls at all. A sliver is enough to say so; more than that
    /// is width taken off every card on the page to say it twice.
    var peek: CGFloat = 8
    var horizontalPadding: CGFloat = 16
    var columnSpacing: CGFloat = 14
    var rowSpacing: CGFloat = 14
    /// How tall one row is. Fixed rather than measured, because a
    /// `GeometryReader` has to be told its own height - see `railHeight`.
    var rowHeight: CGFloat = 56

    @ViewBuilder var row: (Item) -> RowContent

    /// Held rather than computed.
    ///
    /// This used to be a computed property, which re-strided and re-sliced the
    /// whole item array on every single body evaluation - and a body
    /// evaluation happens on every frame of a drag. On a catalogue of any size
    /// that is what made the rail hitch for a moment after each release.
    @State private var columns: [[Item]] = []

    @State private var index = 0
    /// Plain state rather than `@GestureState`, which resets to zero the
    /// instant the gesture ends and does so outside any animation: the rail
    /// jumped back by the drag distance and only then sprang to the new
    /// column. Holding it here lets the release animate both halves at once.
    @State private var drag: CGFloat = 0
    /// nil until the gesture commits to an axis. See `lockDirection`.
    @State private var isHorizontalDrag: Bool?

    private func rebuildColumns() {
        columns = stride(from: 0, to: items.count, by: rowsPerColumn).map {
            Array(items[$0..<min($0 + rowsPerColumn, items.count)])
        }
        index = min(index, max(columns.count - 1, 0))
    }

    /// Which way the finger committed on this drag.
    ///
    /// Decided once, from the first movement past the threshold, and held for
    /// the rest of the gesture so a rail cannot start paging halfway through a
    /// vertical scroll.
    private func lockDirection(_ translation: CGSize) {
        guard isHorizontalDrag == nil else { return }
        guard abs(translation.width) > 4 || abs(translation.height) > 4 else { return }
        let horizontal = abs(translation.width) > abs(translation.height)
        isHorizontalDrag = horizontal
        if horizontal { RailPagingState.shared.isPaging = true }
    }

    var body: some View {
        GeometryReader { proxy in
            let columnWidth = max(proxy.size.width - horizontalPadding * 2 - peek, 1)
            let stride = columnWidth + columnSpacing
            let lastIndex = max(columns.count - 1, 0)
            let offset = -CGFloat(index) * stride + drag

            HStack(alignment: .top, spacing: columnSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    VStack(spacing: rowSpacing) {
                        ForEach(column) { item in
                            row(item)
                        }
                        // Short final columns would otherwise centre their
                        // rows against the taller ones beside them.
                        if column.count < rowsPerColumn {
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(width: columnWidth, alignment: .top)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .offset(x: offset)
            // Simultaneous, not exclusive: an exclusive gesture here claimed
            // every drag that started on a rail, so the page behind it could
            // only be scrolled from the thin strips between rails. Sharing the
            // gesture lets the enclosing ScrollView see a vertical drag, and
            // the axis lock below keeps the rail itself out of the way of one.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        lockDirection(value.translation)
                        guard isHorizontalDrag == true else { return }
                        // Rubber-band past the ends rather than letting the
                        // rail be dragged into empty space.
                        let raw = value.translation.width
                        let atStart = index == 0 && raw > 0
                        let atEnd = index == lastIndex && raw < 0
                        drag = (atStart || atEnd) ? raw * 0.35 : raw
                    }
                    .onEnded { value in
                        defer {
                            isHorizontalDrag = nil
                            // Hopped rather than cleared here: this and the
                            // buttons' own actions both run off the same
                            // touch-up, in an order SwiftUI does not promise.
                            DispatchQueue.main.async {
                                RailPagingState.shared.isPaging = false
                            }
                        }
                        guard isHorizontalDrag == true else {
                            drag = 0
                            return
                        }
                        // Predicted end, not the finger's last position: a
                        // short fast flick and a long slow drag should both
                        // advance one column, which is what the predicted
                        // value already encodes.
                        let travel = value.predictedEndTranslation.width
                        let steps = (travel / stride).rounded()
                        // A deliberate flick that falls short of a full column
                        // should still move, so any decisive gesture counts.
                        let fallback: CGFloat = abs(travel) > columnWidth * 0.22
                            ? (travel < 0 ? -1 : 1) : 0
                        let delta = Int(steps == 0 ? fallback : steps)
                        withAnimation(.interactiveSpring(response: 0.35, dampingFraction: 0.86)) {
                            index = min(max(index - delta, 0), lastIndex)
                            drag = 0
                        }
                    }
            )
        }
        .frame(height: railHeight)
        .clipped()
        .onAppear(perform: rebuildColumns)
        .onChange(of: items.count) { _ in
            // The catalogue re-sorts underneath a rail as App Store metadata
            // arrives; an index left pointing past the new end would render
            // a blank rail.
            rebuildColumns()
        }
    }

    private var railHeight: CGFloat {
        CGFloat(rowsPerColumn) * rowHeight
            + CGFloat(rowsPerColumn - 1) * rowSpacing
    }
}
