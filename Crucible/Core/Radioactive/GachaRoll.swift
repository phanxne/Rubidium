//
//  GachaRoll.swift
//  Crucible
//
//  Rarity for the loot-box unpacking ceremony.
//
//  The roll is a genuine random draw, not a function of the app: the joke is
//  the slot machine, and a slot machine that always gives the same app the
//  same result is a lookup table. What the roll does not touch is the work -
//  the app is already signed and registered before any of this appears, so a
//  legendary pull and a common pull produce byte-identical output.
//

import Foundation
import SwiftUI

enum GachaRarity: String, CaseIterable, Identifiable, Sendable {

    case common, uncommon, rare, legendary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .common:    return "Common"
        case .uncommon:  return "Uncommon"
        case .rare:      return "Rare"
        case .legendary: return "Legendary"
        }
    }

    /// Draw weights. They add up to 100 so the odds can be printed honestly.
    var weight: Int {
        switch self {
        case .common:    return 60
        case .uncommon:  return 25
        case .rare:      return 12
        case .legendary: return 3
        }
    }

    var tint: Color {
        switch self {
        case .common:    return Color(hex: "#9AA0A6")
        case .uncommon:  return Color(hex: "#3CB371")
        case .rare:      return Color(hex: "#4A90E2")
        case .legendary: return Color(hex: "#FFA520")
        }
    }

    /// How long the reveal insists on holding the screen. The blurb promises a
    /// ten-second light show for a rare pull, and the blurb is the contract.
    var showDuration: TimeInterval {
        switch self {
        case .common:    return 0.6
        case .uncommon:  return 1.5
        case .rare:      return 10
        case .legendary: return 14
        }
    }

    var line: String {
        switch self {
        case .common:
            return "It is the app you asked for. There was never anything else in the box."
        case .uncommon:
            return "Marginally better than the last one, in no measurable way."
        case .rare:
            return "A rare pull. Identical to a common pull, held for longer."
        case .legendary:
            return "Legendary. Three in a hundred. The app is exactly the same."
        }
    }

    /// Picks a rarity by weight.
    static func roll(using generator: inout some RandomNumberGenerator) -> GachaRarity {
        let total = allCases.reduce(0) { $0 + $1.weight }
        var ticket = Int.random(in: 0..<total, using: &generator)

        for rarity in allCases {
            if ticket < rarity.weight { return rarity }
            ticket -= rarity.weight
        }
        return .common
    }

    static func roll() -> GachaRarity {
        var generator = SystemRandomNumberGenerator()
        return roll(using: &generator)
    }
}
