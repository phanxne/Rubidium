//
//  AppearanceView.swift
//  Rubidium
//

import SwiftUI

struct AppearanceView: View {

    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var customColor: Color = Color(hex: AccentPreset.rubidium.hex)
    @State private var iconID = AppIconOption.all[0].id
    @State private var iconError: String?

    private let columns = [GridItem(.adaptive(minimum: 56), spacing: 14)]
    private let iconColumns = [GridItem(.adaptive(minimum: 76), spacing: 16)]

    var body: some View {
        List {
            Section("Theme") {
                Picker("Appearance", selection: $theme.colorSchemePreference) {
                    ForEach(ColorSchemePreference.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(AccentPreset.all) { preset in
                        swatch(for: preset)
                    }
                }
                .padding(.vertical, 6)

                ColorPicker("Custom colour", selection: $customColor, supportsOpacity: false)
                    .onChange(of: customColor) { newValue in
                        theme.selectCustom(newValue)
                    }
            } header: {
                Text("Accent")
            } footer: {
                Text("Dark mode uses a lightened version of the accent automatically - a deep "
                   + "colour like Cobalt is unreadable against a dark background otherwise.")
            }

            Section {
                Toggle("Dynamic Accent Color", isOn: $theme.usesDynamicAccent)
            } footer: {
                Text("Colours each app's own actions - Get, Sign, Install - with the colour its "
                   + "icon is mostly made of. Everything that is not about one app keeps the "
                   + "accent above.")
            }

            if AppIconManager.isSupported {
                Section {
                    LazyVGrid(columns: iconColumns, spacing: 16) {
                        ForEach(AppIconOption.all) { icon in
                            iconSwatch(for: icon)
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("App Icon")
                } footer: {
                    Text("Choosing an icon also moves the accent to match it.")
                }
            }
        }
        .alert("Couldn't change the icon",
               isPresented: Binding(get: { iconError != nil },
                                    set: { if !$0 { iconError = nil } })) {
            Button("OK", role: .cancel) { iconError = nil }
        } message: {
            Text(iconError ?? "")
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if theme.selectedPreset == nil {
                customColor = Color(hex: theme.customAccentHex)
            }
            iconID = AppIconManager.current.id
        }
    }

    /// The Rb wordmark on the icon's own ground.
    ///
    /// Drawn rather than shipped as a preview image: the icons are Icon
    /// Composer bundles with no raster the app can load, and a second copy of
    /// each one as a PNG is a second thing to keep in step with the first.
    private func iconSwatch(for icon: AppIconOption) -> some View {
        let isSelected = iconID == icon.id

        return Button {
            select(icon)
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(icon.color)
                    .frame(width: 60, height: 60)
                    .overlay(
                        Text("Rb")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .foregroundStyle(icon.color.isLight ? .black : .white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isSelected ? 0.85 : 0.12),
                                          lineWidth: isSelected ? 2.5 : 0.5)
                    )

                Text(icon.name)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func select(_ icon: AppIconOption) {
        Task {
            do {
                try await AppIconManager.select(icon)
                iconID = icon.id
                theme.selectPreset(icon.accent)
            } catch {
                // The system refused it, so the icon on the home screen is
                // still the old one - say so rather than leaving the picker
                // showing a selection that did not happen.
                iconID = AppIconManager.current.id
                iconError = error.localizedDescription
            }
        }
    }

    private func swatch(for preset: AccentPreset) -> some View {
        let isSelected = theme.accentPresetID == preset.id

        return Button {
            theme.selectPreset(preset)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(colorScheme == .dark ? preset.dark : preset.light)
                        .frame(width: 40, height: 40)
                        // The swatch draws at 40pt and the selection ring at
                        // 48, so the target changed size depending on whether
                        // it was already chosen - and was under 44pt in the
                        // state you actually tap from.
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())

                    if isSelected {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.8), lineWidth: 2)
                            .frame(width: 48, height: 48)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(height: 50)

                Text(preset.name)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}
