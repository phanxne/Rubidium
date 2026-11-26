//
//  AppStoreMetrics.swift
//  Rubidium
//
//  Layout constants measured from the App Store on an iPhone 11 (414 x 896 pt)
//  with Tools/design-diff. The source of each number is docs/appstore-metrics.md;
//  run `python3 -I Tools/design-diff/diff.py` to check the app still matches.
//

import SwiftUI

enum AppStoreMetrics {

    /// Side margin of every shelf header, card and row.
    static let margin: CGFloat = 20

    /// Gap between neighbouring columns and cards in a rail.
    static let railGap: CGFloat = 10

    /// The icon in a lockup row, drawn size.
    static let lockupIcon: CGFloat = 62

    /// Icon edge to the start of the title.
    static let lockupIconGap: CGFloat = 10

    /// Top of one row to the top of the next in a stacked column.
    static let lockupRowPitch: CGFloat = 78

    /// Title line to subtitle line inside a lockup row.
    static let lockupTitleToSubtitle: CGFloat = 3
}
