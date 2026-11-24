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
    @Environment(\.colorSchemeContrast) private var contrast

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
        "\(iconURL?.absoluteString ?? "")|\(theme.usesDynamicAccent)|\(colorScheme)|\(contrast)"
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
            .map { Self.readable($0, on: colorScheme, contrast: contrast) }
        withAnimation(.easeInOut(duration: 0.2)) { sampled = resolved }
    }

    /// The sampled colour brought inside the band an accent has to live in.
    ///
    /// `IconPalette` already clamps for a card *background*, which is a
    /// different job: a background only has to stay behind white text, while
    /// an accent also has to be legible as text on the page.
    ///
    /// The clamp that does that cannot be on HSB brightness, because
    /// brightness is blind to hue: yellow and blue at the same brightness
    /// differ by roughly thirteen times in luminance. Clamping brightness
    /// alone left a yellow accent at 1.8:1 against a white page while a blue
    /// one sat at 10.9:1 - six of twelve sampled hues failed in light mode,
    /// and blue inverted to 1.6:1 in dark. So this targets the ratio itself
    /// and moves brightness only as far as the page actually requires,
    /// leaving hue untouched.
    static func readable(_ color: Color,
                         on scheme: ColorScheme,
                         contrast: ColorSchemeContrast = .standard) -> Color {
        let ui = UIColor(color)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard ui.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return color
        }

        // A fully desaturated accent reads as a disabled control rather than
        // a coloured one.
        let adjusted = min(max(saturation, Self.saturationFloor), 0.92)

        // 3:1 is where the system's own colours sit at the default setting -
        // systemOrange measures 2.3:1 on white - and 4.5:1 is the small-text
        // bar they reach only with Increase Contrast on. Matching that keeps
        // a sampled accent as legible as a stock one without turning every
        // warm hue to mud.
        let target = contrast == .increased ? 4.5 : 3.0
        let paper: Double = scheme == .dark ? 0 : 1

        // Walk away from the page and stop at the first value that clears the
        // bar, so a hue already legible keeps the colour the artwork had.
        //
        // Brightness alone is not always enough. A saturated blue at full
        // brightness is still only 2.6:1 on black, because saturated blue has
        // very little luminance at any brightness - so when the walk runs out
        // of room, saturation comes down too, which moves the colour towards
        // the light end rather than round the hue circle.
        let step: CGFloat = scheme == .dark ? 0.02 : -0.02
        let start = scheme == .dark ? max(brightness, 0.45) : min(brightness, 0.95)

        // Where the walk ends up when nothing in range clears the bar.
        var chosenBrightness: CGFloat = scheme == .dark ? 1 : 0.06
        var chosenSaturation = Self.saturationFloor

        var trial = adjusted
        search: while trial >= Self.saturationFloor {
            var candidate = start
            while candidate >= 0.06 && candidate <= 1 {
                if Self.ratio(hue: hue, saturation: trial,
                              brightness: candidate, against: paper) >= target {
                    chosenBrightness = candidate
                    chosenSaturation = trial
                    break search
                }
                candidate += step
            }
            trial -= 0.04
        }

        return Color(hue: Double(hue),
                     saturation: Double(chosenSaturation),
                     brightness: Double(chosenBrightness))
    }

    /// Below this an accent stops reading as a colour at all.
    private static let saturationFloor: CGFloat = 0.35

    /// WCAG relative luminance, the measure `readable` clamps against.
    private static func ratio(hue: CGFloat,
                              saturation: CGFloat,
                              brightness: CGFloat,
                              against paper: Double) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            .getRed(&r, green: &g, blue: &b, alpha: &a)
        let channel = { (value: CGFloat) -> Double in
            let v = Double(value)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        return (max(luminance, paper) + 0.05) / (min(luminance, paper) + 0.05)
    }
}

extension View {

    /// Tints this subtree with the app's own artwork, where the user asked for
    /// that. A no-op otherwise.
    func appAccent(iconURL: URL?) -> some View {
        modifier(AppAccentModifier(iconURL: iconURL))
    }
}

extension Color {

    /// This colour, darkened only as far as white text on it needs.
    ///
    /// An accent is brought to a band that reads as *text* on the dark page,
    /// which for a red or a blue means lighter. Used as the fill of a button
    /// with a white label, that same lightness puts white on pale pink at
    /// about 2:1. A fill needs the opposite correction - stay behind the
    /// white - and moves brightness down in small steps until white clears
    /// 4.5:1, so a colour that already holds the label is left exactly as it
    /// was.
    var behindWhiteText: Color {
        let ui = UIColor(self)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard ui.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return self
        }
        var candidate = brightness
        while candidate > 0.2 {
            let luminance = Self.luminance(UIColor(hue: hue, saturation: saturation,
                                                   brightness: candidate, alpha: 1))
            if 1.05 / (luminance + 0.05) >= 4.5 { break }
            candidate -= 0.03
        }
        return Color(hue: Double(hue), saturation: Double(saturation), brightness: Double(candidate))
    }

    private static func luminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double {
            let c = Double(c)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
