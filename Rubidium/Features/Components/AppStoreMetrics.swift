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

    /// Last row of one shelf to the top of the next shelf's header.
    static let shelfGap: CGFloat = 31

    /// Space above and below a shelf header's text. Chosen so the title's ink
    /// starts 14pt down and the first icon is 34.5pt below it, as in the App
    /// Store, once the 8pt a row keeps above its icon is counted.
    static let shelfHeaderTop: CGFloat = 10
    static let shelfHeaderBottom: CGFloat = 5

    /// The chip row to the first card under it.
    static let chipsToContent: CGFloat = 12

    /// A row is centred in its 78pt cell, so its 62pt icon has this above and
    /// below it. The App Store's rows have none, so it comes off the gaps.
    static let lockupRowInset: CGFloat = (lockupRowPitch - lockupIcon) / 2

    /// The editorial card: 329 tall, of which the bottom 66 is the lockup bar.
    static let cardHeight: CGFloat = 329
    static let cardBarHeight: CGFloat = 66
    static let cardRadius: CGFloat = 20
    static let cardInset: CGFloat = 16
}
