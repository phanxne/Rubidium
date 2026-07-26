//
//  AppearanceView.swift
//  Crucible
//

import SwiftUI

struct AppearanceView: View {

    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var customColor: Color = Color(hex: AccentPreset.crucible.hex)

    private let columns = [GridItem(.adaptive(minimum: 56), spacing: 14)]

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
                   + "colour like Crucible's navy is unreadable against a dark background otherwise.")
            }

            Section {
                Picker("Source display style", selection: $theme.sourceDisplayStyle) {
                    ForEach(SourceDisplayStyle.allCases) { Text($0.rawValue).tag($0) }
                }
            } header: {
                Text("Sources")
            } footer: {
                Text("Big description shows each app's full summary in the list instead of one line.")
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if theme.selectedPreset == nil {
                customColor = Color(hex: theme.customAccentHex)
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
