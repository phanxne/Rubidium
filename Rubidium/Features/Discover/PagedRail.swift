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

    @State private var index = 0
    /// Plain state rather than `@GestureState`, which resets to zero the
    /// instant the gesture ends and does so outside any animation: the rail
    /// jumped back by the drag distance and only then sprang to the new
    /// column. Holding it here lets the release animate both halves at once.
    @State private var drag: CGFloat = 0

    private var columns: [[Item]] {
        stride(from: 0, to: items.count, by: rowsPerColumn).map {
            Array(items[$0..<min($0 + rowsPerColumn, items.count)])
        }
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
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        // Rubber-band past the ends rather than letting the
                        // rail be dragged into empty space.
                        let raw = value.translation.width
                        let atStart = index == 0 && raw > 0
                        let atEnd = index == lastIndex && raw < 0
                        drag = (atStart || atEnd) ? raw * 0.35 : raw
                    }
                    .onEnded { value in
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
        .onChange(of: items.count) { _ in
            // The catalogue re-sorts underneath a rail as App Store metadata
            // arrives; an index left pointing past the new end would render
            // a blank rail.
            index = min(index, max(columns.count - 1, 0))
        }
    }

    private var railHeight: CGFloat {
        CGFloat(rowsPerColumn) * rowHeight
            + CGFloat(rowsPerColumn - 1) * rowSpacing
    }
}
