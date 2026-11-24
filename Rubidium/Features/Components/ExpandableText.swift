//
//  ExpandableText.swift
//  Rubidium
//
//  Text that is clamped to a few lines, with a "more" control only when
//  something is actually cut off.
//
//  A length threshold was used for this before, and it was wrong both ways:
//  a short description with a few line breaks was clamped to three lines with
//  nothing offered to read the rest, and a long one that fit in three wide
//  lines still got a button that did nothing. Measuring the text is the only
//  answer that does not guess.
//

import SwiftUI

struct ExpandableText: View {

    let text: String
    var lineLimit = 3
    var font: Font = .subheadline
    var moreTitle = "more"
    var lessTitle = "less"

    @State private var isExpanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0

    private var isTruncated: Bool { fullHeight > clampedHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(font)
                .lineLimit(isExpanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                // Both heights are measured off invisible copies, so what is
                // shown can change (expanded or not) without the answer to
                // "would it be cut off" changing with it.
                .background(measure(lines: lineLimit, into: \.clamped))
                .background(measure(lines: nil, into: \.full))

            if isTruncated || isExpanded {
                Button(isExpanded ? lessTitle : moreTitle) {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                }
                .font(font.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .onPreferenceChange(HeightKey.self) { heights in
            fullHeight = heights.full
            clampedHeight = heights.clamped
        }
    }

    private enum Slot { case full, clamped }

    private func measure(lines: Int?, into slot: KeyPath<HeightKey.Value, CGFloat>) -> some View {
        Text(text)
            .font(font)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .background(GeometryReader { proxy in
                Color.clear.preference(
                    key: HeightKey.self,
                    value: lines == nil
                        ? HeightKey.Value(full: proxy.size.height, clamped: 0)
                        : HeightKey.Value(full: 0, clamped: proxy.size.height))
            })
    }

    private struct HeightKey: PreferenceKey {
        struct Value: Equatable {
            var full: CGFloat = 0
            var clamped: CGFloat = 0
        }
        static var defaultValue = Value()
        static func reduce(value: inout Value, nextValue: () -> Value) {
            let next = nextValue()
            if next.full > 0 { value.full = next.full }
            if next.clamped > 0 { value.clamped = next.clamped }
        }
    }
}
