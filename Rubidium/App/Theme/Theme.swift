//
//  Theme.swift
//  Rubidium
//
//  Appearance settings: colour scheme, accent colour, source display style.
//
//  The default accent (#FF002F) is already bright and saturated, so it only
//  needs a small lift for dark backgrounds - each accent carries an explicitly
//  lightened dark-mode variant rather than being used raw in both.
//

import SwiftUI

// MARK: - Colour helpers

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)

        let r, g, b, a: Double
        switch cleaned.count {
        case 8:  // RRGGBBAA
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        default: // RRGGBB
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    /// Blends toward white. Used to lift a dark accent into legibility on a
    /// dark background.
    func lightened(by amount: Double) -> Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let t = CGFloat(min(max(amount, 0), 1))
        return Color(.sRGB,
                     red: Double(r + (1 - r) * t),
                     green: Double(g + (1 - g) * t),
                     blue: Double(b + (1 - b) * t),
                     opacity: Double(a))
    }

    /// Whether black text reads better on this colour than white does.
    var isLight: Bool {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        // Rec. 709 luma, which weights green the way the eye does - a plain
        // average calls a saturated green dark and a saturated blue light.
        return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.6
    }

    /// The mirror of `lightened(by:)`, for accents that are too pale to read
    /// on a light background.
    func darkened(by amount: Double) -> Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let t = CGFloat(1 - min(max(amount, 0), 1))
        return Color(.sRGB,
                     red: Double(r * t),
                     green: Double(g * t),
                     blue: Double(b * t),
                     opacity: Double(a))
    }
}

// MARK: - Accent presets

struct AccentPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let hex: String
    /// How far to lift the colour in dark mode. Dark accents need more.
    let darkLift: Double
    /// How far to drop it in light mode, for the pale ones. An accent is text
    /// on a light background as often as it is a filled pill, and a near-white
    /// one is invisible as the former however well it reads as the latter.
    var lightDrop: Double = 0

    var light: Color {
        if id == "rubidium" { return Self.fixedRed }
        return lightDrop > 0 ? Color(hex: hex).darkened(by: lightDrop) : Color(hex: hex)
    }

    var dark: Color { id == "rubidium" ? Self.fixedRed : Color(hex: hex).lightened(by: darkLift) }

    // Explicitly NOT the dynamic Color.red: that auto-shifts to a lighter
    // RGB in dark mode (FF3B30 -> FF453A), which is the exact behaviour
    // asked to be removed - the accent should be one fixed colour
    // regardless of colour scheme.
    private static let fixedRed = Color(red: 0xFF / 255, green: 0x3B / 255, blue: 0x30 / 255)

    static let rubidium = AccentPreset(id: "rubidium", name: "Rubidium",  hex: "#FF3B30", darkLift: 0)

    static let all: [AccentPreset] = [
        .rubidium,
        AccentPreset(id: "ember",     name: "Ember",     hex: "#C2410C", darkLift: 0.20),
        AccentPreset(id: "forge",     name: "Forge",     hex: "#B91C1C", darkLift: 0.22),
        AccentPreset(id: "brass",     name: "Brass",     hex: "#A16207", darkLift: 0.24),
        AccentPreset(id: "moss",      name: "Moss",      hex: "#15803D", darkLift: 0.28),
        AccentPreset(id: "teal",      name: "Teal",      hex: "#0F766E", darkLift: 0.30),
        AccentPreset(id: "azure",     name: "Azure",     hex: "#1D4ED8", darkLift: 0.32),
        AccentPreset(id: "indigo",    name: "Indigo",    hex: "#4338CA", darkLift: 0.30),
        AccentPreset(id: "violet",    name: "Violet",    hex: "#7E22CE", darkLift: 0.28),
        AccentPreset(id: "graphite",  name: "Graphite",  hex: "#334155", darkLift: 0.40),

        // One per alternate app icon, taken from that icon's own ground
        // colour - see `AppIconOption`. Choosing an icon offers to move the
        // accent to its match, and these are what it moves to.
        AccentPreset(id: "cobalt",    name: "Cobalt",    hex: "#0047AB", darkLift: 0.34),
        AccentPreset(id: "cesium",    name: "Cesium",    hex: "#00BFFF", darkLift: 0.10,
                     lightDrop: 0.15),
        AccentPreset(id: "gold",      name: "Gold",      hex: "#D4AF37", darkLift: 0.12,
                     lightDrop: 0.18),
        AccentPreset(id: "silicon",   name: "Silicon",   hex: "#4A5560", darkLift: 0.36),
        AccentPreset(id: "calcium",   name: "Calcium",   hex: "#F5F5F7", darkLift: 0,
                     lightDrop: 0.55),
        AccentPreset(id: "carbon",    name: "Carbon",    hex: "#1C1C1E", darkLift: 0.62)
    ]
}

// MARK: - Preferences

enum ColorSchemePreference: String, CaseIterable, Identifiable {
    case system = "Auto"
    case light  = "Light"
    case dark   = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }
}

// MARK: - Manager

@MainActor
final class ThemeManager: ObservableObject {

    private enum Key {
        static let scheme       = "theme.colorScheme"
        static let accentID      = "theme.accentPresetID"
        static let customAccent  = "theme.customAccentHex"
        static let dynamicAccent = "theme.dynamicAccent"
    }

    @Published var colorSchemePreference: ColorSchemePreference {
        didSet { defaults.set(colorSchemePreference.rawValue, forKey: Key.scheme) }
    }

    /// nil means the custom colour is in use.
    @Published var accentPresetID: String? {
        // Stored as a sentinel rather than removed: a missing key means a
        // first run, which resolves to the default preset, so persisting nil
        // as "no key" made a custom colour revert on every relaunch.
        didSet { defaults.set(accentPresetID ?? Self.customSentinel, forKey: Key.accentID) }
    }

    @Published var customAccentHex: String {
        didSet { defaults.set(customAccentHex, forKey: Key.customAccent) }
    }

    /// Whether an app's own artwork colours the actions that belong to it.
    ///
    /// Off by default. It is a real change in how the app reads - the accent
    /// stops being one colour and becomes per-app - and that is a preference,
    /// not an improvement everyone wants.
    @Published var usesDynamicAccent: Bool {
        didSet { defaults.set(usesDynamicAccent, forKey: Key.dynamicAccent) }
    }

    private static let customSentinel = "custom"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.colorSchemePreference = ColorSchemePreference(
            rawValue: defaults.string(forKey: Key.scheme) ?? "") ?? .dark
        let storedID = defaults.object(forKey: Key.accentID) as? String
        self.accentPresetID = storedID == Self.customSentinel
            ? nil
            : (storedID ?? AccentPreset.rubidium.id)
        self.customAccentHex = defaults.string(forKey: Key.customAccent) ?? AccentPreset.rubidium.hex
        self.usesDynamicAccent = defaults.bool(forKey: Key.dynamicAccent)
    }

    var selectedPreset: AccentPreset? {
        guard let accentPresetID else { return nil }
        return AccentPreset.all.first { $0.id == accentPresetID }
    }

    /// Accent for the given scheme, lifted when dark so a deep colour stays visible.
    func accent(for scheme: ColorScheme) -> Color {
        if let preset = selectedPreset {
            return scheme == .dark ? preset.dark : preset.light
        }
        let custom = Color(hex: customAccentHex)
        return scheme == .dark ? custom.lightened(by: 0.35) : custom
    }

    func selectPreset(_ preset: AccentPreset) {
        accentPresetID = preset.id
    }

    func selectCustom(_ color: Color) {
        customAccentHex = color.hexString
        accentPresetID = nil
    }
}

// MARK: - Environment plumbing

/// Applies the resolved accent, which needs the *effective* colour scheme -
/// something only a view can read, since it depends on both the user's
/// preference and the system setting.
/// The resolved accent, as a concrete `Color`.
///
/// `.tint()` covers anything that can take a `ShapeStyle`, which is most of
/// the app. It does not cover the cases that need to build something out of
/// the colour - a gradient, or a colour with opacity applied - and the obvious
/// stand-in there, `Color.accentColor`, is wrong: it reads the asset catalog,
/// not the environment, so with no AccentColor asset in the bundle it silently
/// resolves to the system blue regardless of the accent the user picked.
private struct ThemeAccentKey: EnvironmentKey {
    static let defaultValue = Color.accentColor
}

extension EnvironmentValues {
    var themeAccent: Color {
        get { self[ThemeAccentKey.self] }
        set { self[ThemeAccentKey.self] = newValue }
    }
}

struct AccentedRootModifier: ViewModifier {
    @ObservedObject var theme: ThemeManager
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let effective = theme.colorSchemePreference.colorScheme ?? systemScheme
        let accent = theme.accent(for: effective)
        content
            .tint(accent)
            .environment(\.themeAccent, accent)
            .preferredColorScheme(theme.colorSchemePreference.colorScheme)
            .onAppear { Self.syncUIKitAppearance(with: accent) }
            .onChange(of: accent) { newValue in Self.syncUIKitAppearance(with: newValue) }
    }

    /// SwiftUI's .tint() only reaches SwiftUI-native controls. UISegmentedControl
    /// (every .pickerStyle(.segmented) in the app) and UISwitch are UIKit views
    /// bridged in, and don't read the environment tint - without this they stay
    /// on the system default blue regardless of the selected accent.
    private static func syncUIKitAppearance(with color: Color) {
        let uiColor = UIColor(color)
        UISegmentedControl.appearance().selectedSegmentTintColor = uiColor
        UISwitch.appearance().onTintColor = uiColor
    }
}

extension View {
    func accented(by theme: ThemeManager) -> some View {
        modifier(AccentedRootModifier(theme: theme))
    }
}
