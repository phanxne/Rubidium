//
//  AppIconOption.swift
//  Rubidium
//
//  The home-screen icons the app ships, and the accent each one belongs to.
//
//  Every icon is the same Rb wordmark on a different ground, so the set is
//  really a set of colours - which is why picking one offers to move the
//  accent with it. An app whose icon is cobalt and whose buttons are red does
//  not look configurable, it looks unfinished.
//
//  The icons themselves are Icon Composer bundles (`.icon`), which iOS 26
//  renders and earlier systems do not. On iOS 15 to 18 the alternates simply
//  are not offered - `supportsAlternateIcons` answers for the platform, and
//  the primary icon keeps working either way.
//

import SwiftUI
import UIKit

struct AppIconOption: Identifiable, Hashable {

    /// The name `setAlternateIconName(_:)` takes. Nil is the primary icon,
    /// which is the one value that call treats specially.
    let alternateName: String?
    let name: String
    /// The accent preset cut from this icon's own ground colour, read off its
    /// bundle's `icon.json` fill. Choosing the icon offers to move the accent
    /// here too.
    let accentID: String

    var id: String { alternateName ?? "primary" }

    var accent: AccentPreset {
        AccentPreset.all.first { $0.id == accentID } ?? .rubidium
    }

    /// The ground colour, for the swatch in the picker. Not the accent's
    /// light-mode value: the swatch stands for the icon, which is the same
    /// colour in both schemes.
    var color: Color { Color(hex: accent.hex) }

    static let all: [AppIconOption] = [
        // The app's own red. Its ground is a deep maroon that reads as brown
        // on a button, so its accent is the fixed red the app already uses
        // rather than a sample of the artwork.
        AppIconOption(alternateName: nil, name: "Rubidium", accentID: "rubidium"),
        AppIconOption(alternateName: "CobaltIcon", name: "Cobalt", accentID: "cobalt"),
        AppIconOption(alternateName: "CesiumIcon", name: "Cesium", accentID: "cesium"),
        AppIconOption(alternateName: "GoldIcon", name: "Gold", accentID: "gold"),
        AppIconOption(alternateName: "SiliconIcon", name: "Silicon", accentID: "silicon"),
        AppIconOption(alternateName: "CalciumIcon", name: "Calcium", accentID: "calcium"),
        AppIconOption(alternateName: "CarbonIcon", name: "Carbon", accentID: "carbon"),
    ]
}

/// Reads and sets the home-screen icon.
///
/// Thin on purpose: the system owns this state, and keeping a copy of it in
/// `UserDefaults` is how an icon picker ends up disagreeing with the home
/// screen after a restore or a failed set.
@MainActor
enum AppIconManager {

    static var isSupported: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    static var current: AppIconOption {
        let name = UIApplication.shared.alternateIconName
        return AppIconOption.all.first { $0.alternateName == name } ?? AppIconOption.all[0]
    }

    /// Sets the icon, or does nothing if it is already the one in use.
    ///
    /// Setting the icon that is already set still shows the system's "You have
    /// changed the icon" alert on some releases, which is a strange thing to
    /// see after tapping the icon you already had.
    static func select(_ option: AppIconOption) async throws {
        guard UIApplication.shared.alternateIconName != option.alternateName else { return }
        try await UIApplication.shared.setAlternateIconName(option.alternateName)
    }
}
