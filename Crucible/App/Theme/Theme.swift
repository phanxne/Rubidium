//
//  Theme.swift
//  Crucible
//
//  Appearance settings: colour scheme, accent colour, source display style.
//
//  The default accent (#316482) is a mid-tone blue. It reads fine on white as-is,
//  and only needs a modest lift for dark backgrounds, so each accent carries an
//  explicitly lightened dark-mode variant rather than being used raw in both.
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
}

// MARK: - Accent presets

struct AccentPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let hex: String
    /// How far to lift the colour in dark mode. Dark accents need more.
    let darkLift: Double

    var light: Color { Color(hex: hex) }
    var dark: Color { Color(hex: hex).lightened(by: darkLift) }

    static let crucible = AccentPreset(id: "crucible", name: "Crucible",  hex: "#316482", darkLift: 0.28)

    static let all: [AccentPreset] = [
        .crucible,
        AccentPreset(id: "ember",     name: "Ember",     hex: "#C2410C", darkLift: 0.20),
        AccentPreset(id: "forge",     name: "Forge",     hex: "#B91C1C", darkLift: 0.22),
        AccentPreset(id: "brass",     name: "Brass",     hex: "#A16207", darkLift: 0.24),
        AccentPreset(id: "moss",      name: "Moss",      hex: "#15803D", darkLift: 0.28),
        AccentPreset(id: "teal",      name: "Teal",      hex: "#0F766E", darkLift: 0.30),
        AccentPreset(id: "azure",     name: "Azure",     hex: "#1D4ED8", darkLift: 0.32),
        AccentPreset(id: "indigo",    name: "Indigo",    hex: "#4338CA", darkLift: 0.30),
        AccentPreset(id: "violet",    name: "Violet",    hex: "#7E22CE", darkLift: 0.28),
        AccentPreset(id: "graphite",  name: "Graphite",  hex: "#334155", darkLift: 0.40)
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

/// How repository app rows are rendered.
enum SourceDisplayStyle: String, CaseIterable, Identifiable {
    case compact = "Default"
    case detailed = "Big description"

    var id: String { rawValue }
}

// MARK: - Manager

@MainActor
final class ThemeManager: ObservableObject {

    private enum Key {
        static let scheme       = "theme.colorScheme"
        static let accentID     = "theme.accentPresetID"
        static let customAccent = "theme.customAccentHex"
        static let sourceStyle  = "theme.sourceDisplayStyle"
    }

    @Published var colorSchemePreference: ColorSchemePreference {
        didSet { defaults.set(colorSchemePreference.rawValue, forKey: Key.scheme) }
    }

    /// nil means the custom colour is in use.
    @Published var accentPresetID: String? {
        didSet { defaults.set(accentPresetID, forKey: Key.accentID) }
    }

    @Published var customAccentHex: String {
        didSet { defaults.set(customAccentHex, forKey: Key.customAccent) }
    }

    @Published var sourceDisplayStyle: SourceDisplayStyle {
        didSet { defaults.set(sourceDisplayStyle.rawValue, forKey: Key.sourceStyle) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.colorSchemePreference = ColorSchemePreference(
            rawValue: defaults.string(forKey: Key.scheme) ?? "") ?? .system
        self.accentPresetID = defaults.object(forKey: Key.accentID) as? String
            ?? AccentPreset.crucible.id
        self.customAccentHex = defaults.string(forKey: Key.customAccent) ?? AccentPreset.crucible.hex
        self.sourceDisplayStyle = SourceDisplayStyle(
            rawValue: defaults.string(forKey: Key.sourceStyle) ?? "") ?? .compact
    }

    var selectedPreset: AccentPreset? {
        guard let accentPresetID else { return nil }
        return AccentPreset.all.first { $0.id == accentPresetID }
    }

    /// Accent for the given scheme, lifted when dark so a deep navy stays visible.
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
struct AccentedRootModifier: ViewModifier {
    @ObservedObject var theme: ThemeManager
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let effective = theme.colorSchemePreference.colorScheme ?? systemScheme
        let accent = theme.accent(for: effective)
        content
            .tint(accent)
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
