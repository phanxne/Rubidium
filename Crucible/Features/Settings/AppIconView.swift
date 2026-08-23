//
//  AppIconView.swift
//  Crucible
//
//  Settings › App Icon.
//
//  The alternate icons are declared in Info.plist but their artwork is not
//  checked in - the icon files are yours to supply. Rather than hiding the
//  feature until then, this screen shows each slot and says plainly when its
//  file is missing, so dropping the PNGs in is the only remaining step.
//
//  Icons are loose PNGs in the bundle root rather than asset-catalog entries.
//  Alternate icons work either way, and loose files can be replaced without
//  touching the project.
//

import SwiftUI

struct AppIconOption: Identifiable, Hashable {
    /// nil is the primary icon; anything else must match a key under
    /// CFBundleIcons › CFBundleAlternateIcons in Info.plist.
    let alternateName: String?
    let title: String
    let detail: String
    /// Base filename in the bundle, used both to preview the art and to check
    /// whether it has been supplied yet.
    let fileName: String
    /// The icon's dominant colour, so the Settings row can be tinted to match
    /// whichever icon is currently set. Declared rather than sampled from the
    /// PNG: sampling would make the row's colour change silently if the artwork
    /// were ever swapped, and these are picked to read against both appearances.
    let tintHex: String

    var tint: Color { Color(hex: tintHex) }

    var id: String { alternateName ?? "primary" }

    /// The 60pt @2x/@3x variants iOS looks for.
    var previewImage: UIImage? {
        UIImage(named: fileName) ?? UIImage(named: "\(fileName)@2x")
    }

    static let all: [AppIconOption] = [
        AppIconOption(alternateName: nil,
                      title: "Ember",
                      detail: "Warm, high contrast — the default",
                      fileName: "AltIcon-Ember",
                      tintHex: "#F0562E"),
        AppIconOption(alternateName: "Crucible",
                      title: "Crucible",
                      detail: "The original mark",
                      fileName: "AppIcon",
                      tintHex: "#C2410C"),
        AppIconOption(alternateName: "Forge",
                      title: "Forge",
                      detail: "Dark, monochrome",
                      fileName: "AltIcon-Forge",
                      tintHex: "#8A8F98"),
        AppIconOption(alternateName: "Slate",
                      title: "Slate",
                      detail: "Muted, low key",
                      fileName: "AltIcon-Slate",
                      tintHex: "#5B7C99"),
        AppIconOption(alternateName: "Classic",
                      title: "Classic",
                      detail: "Flat, no gradient",
                      fileName: "AltIcon-Classic",
                      tintHex: "#D6A21C")
    ]
}

extension AppIconOption {
    /// The option matching the icon iOS currently has set, falling back to the
    /// primary one. Read on the main actor because alternateIconName is.
    @MainActor static var current: AppIconOption {
        let name = UIApplication.shared.alternateIconName
        return all.first { $0.alternateName == name } ?? all[0]
    }
}

struct AppIconView: View {

    @State private var current: String?
    @State private var errorMessage: String?

    private var supported: Bool { UIApplication.shared.supportsAlternateIcons }

    var body: some View {
        List {
            if !supported {
                Section {
                    Label("This device does not support alternate app icons.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                ForEach(AppIconOption.all) { option in
                    Button {
                        select(option)
                    } label: {
                        row(for: option)
                    }
                    .disabled(!supported || option.previewImage == nil)
                }
            } footer: {
                Text("Changing the icon shows a system alert that cannot be suppressed. "
                   + "That is iOS behaviour, not Crucible's.")
            }

            if AppIconOption.all.contains(where: { $0.previewImage == nil }) {
                Section {
                    Text("Greyed-out icons have no artwork in the bundle yet. Add a 1024×1024 "
                       + "PNG named after each slot (for example AltIcon-Ember@2x.png and "
                       + "AltIcon-Ember@3x.png at 120px and 180px) and rebuild.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "xmark.octagon.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { current = UIApplication.shared.alternateIconName }
    }

    private func row(for option: AppIconOption) -> some View {
        HStack(spacing: 12) {
            Group {
                if let image = option.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                        .overlay {
                            Image(systemName: "questionmark")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .foregroundStyle(.primary)
                Text(option.previewImage == nil ? "Artwork not supplied" : option.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if current == option.alternateName {
                Image(systemName: "checkmark")
                    .foregroundStyle(Color.accentColor)
                    .fontWeight(.semibold)
            }
        }
        .padding(.vertical, 4)
    }

    private func select(_ option: AppIconOption) {
        guard current != option.alternateName else { return }

        UIApplication.shared.setAlternateIconName(option.alternateName) { error in
            Task { @MainActor in
                if let error {
                    errorMessage = error.localizedDescription
                } else {
                    errorMessage = nil
                    current = UIApplication.shared.alternateIconName
                }
            }
        }
    }
}
