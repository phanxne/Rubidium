//
//  DynamicAccent.swift
//  Rubidium
//
//  Colours an app's own actions with the app's own artwork.
//
//  With Dynamic Accent Color on, the Get pill on Spotify's page is Spotify
//  green and the one on Instagram's is Instagram magenta, while the accent
//  everywhere that is not about one particular app - the tab bar, Settings,
//  the install queue - stays whatever the user picked.
//
//  Two things make that safe to do:
//
//  - The colour comes from `IconPalette`, which scores by *area* rather than
//    by the most vivid pixel it can find. That distinction is the whole
//    difference between Finch reading as grey, which it is, and reading as
//    canary yellow because of a small beak.
//  - It is then pulled into a band a control can actually be read at. An
//    accent is white text on a filled pill in one place and tinted text on the
//    page background in another, and an unadjusted sample fails one of those
//    two nearly every time - Threads' near-black vanishes as text on dark,
//    Notion's off-white vanishes as a pill in light.
//
//  Until the artwork resolves - and whenever the setting is off - this hands
//  back the environment's existing accent, so the control is never uncoloured
//  and never flashes through a placeholder hue.
//

import SwiftUI

/// Applies the artwork's colour to everything inside, when the setting is on.
///
/// Scoped rather than global on purpose: this goes on the subtree that belongs
/// to one app, never on a screen that lists many.
struct AppAccentModifier: ViewModifier {

    let iconURL: URL?

    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.colorScheme) private var colorScheme

    @State private var sampled: Color?

    func body(content: Content) -> some View {
        let accent = sampled ?? themeAccent
        content
            .tint(accent)
            .environment(\.themeAccent, accent)
            .task(id: taskKey) { await resolve() }
    }

    /// Re-runs when the artwork changes, when the setting is switched, and
    /// when the scheme flips - the readable form of one sample differs
    /// between light and dark.
    private var taskKey: String {
        "\(iconURL?.absoluteString ?? "")|\(theme.usesDynamicAccent)|\(colorScheme)"
    }

    private func resolve() async {
        guard theme.usesDynamicAccent else {
            sampled = nil
            return
        }
        // Assigned whether or not there is a colour. Returning early on a
        // miss left the previous app's colour in place, and these rows are
        // reused - Discover's rails re-sort under a stable identity - so the
        // Get button on one app ended up wearing another app's colour, which
        // is the one thing this is for.
        let resolved = await IconPalette.shared.color(for: iconURL)
            .map { Self.readable($0, on: colorScheme) }
        withAnimation(.easeInOut(duration: 0.2)) { sampled = resolved }
    }

    /// The sampled colour brought inside the band an accent has to live in.
    ///
    /// `IconPalette` already clamps for a card *background*, which is a
    /// different job: a background only has to stay behind white text, while
    /// an accent also has to be legible as text on the page. So this floors
    /// the brightness in dark mode and ceilings it in light, and floors the
    /// saturation in both - a fully desaturated accent reads as a disabled
    /// control rather than a coloured one.
    static func readable(_ color: Color, on scheme: ColorScheme) -> Color {
        let ui = UIColor(color)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard ui.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return color
        }

        let adjustedSaturation = min(max(saturation, 0.35), 0.92)
        let adjustedBrightness = scheme == .dark
            ? min(max(brightness, 0.62), 1.0)
            : min(max(brightness, 0.42), 0.78)

        return Color(hue: Double(hue),
                     saturation: Double(adjustedSaturation),
                     brightness: Double(adjustedBrightness))
    }
}

extension View {

    /// Tints this subtree with the app's own artwork, where the user asked for
    /// that. A no-op otherwise.
    func appAccent(iconURL: URL?) -> some View {
        modifier(AppAccentModifier(iconURL: iconURL))
    }
}
