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
    /// The accent preset this icon pairs with. Choosing the icon offers to
    /// move the accent here too.
    let accentID: String
    /// The icon's own ground, read off its bundle's `icon.json` fill.
    ///
    /// Separate from the accent because for one icon they differ: Rubidium's
    /// ground is a deep maroon that reads as brown on a button, so its accent
    /// is the app's fixed red instead - and drawing the swatch from the accent
    /// meant the first swatch in the picker did not look like the icon it
    /// installs.
    let groundHex: String

    var id: String { alternateName ?? "primary" }

    var accent: AccentPreset {
        AccentPreset.all.first { $0.id == accentID } ?? .rubidium
    }

    /// The swatch's colour. The same in both schemes: it stands for the icon,
    /// and an icon does not change with the appearance setting.
    var color: Color { Color(hex: groundHex) }

    static let all: [AppIconOption] = [
        // Grounds are `icon.json`'s own fills. Rubidium's is the one that
        // differs from its accent - see `groundHex`.
        AppIconOption(alternateName: nil, name: "Rubidium",
                      accentID: "rubidium", groundHex: "#8D0000"),
        AppIconOption(alternateName: "CobaltIcon", name: "Cobalt",
                      accentID: "cobalt", groundHex: "#0047AB"),
        AppIconOption(alternateName: "CesiumIcon", name: "Cesium",
                      accentID: "cesium", groundHex: "#00BFFF"),
        AppIconOption(alternateName: "GoldIcon", name: "Gold",
                      accentID: "gold", groundHex: "#D4AF37"),
        AppIconOption(alternateName: "SiliconIcon", name: "Silicon",
                      accentID: "silicon", groundHex: "#4A5560"),
        AppIconOption(alternateName: "CalciumIcon", name: "Calcium",
                      accentID: "calcium", groundHex: "#F5F5F7"),
        AppIconOption(alternateName: "CarbonIcon", name: "Carbon",
                      accentID: "carbon", groundHex: "#1C1C1E"),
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
