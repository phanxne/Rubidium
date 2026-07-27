//
//  ImportCertificateSheet.swift
//  Crucible
//
//  Imports a .p12 + password + .mobileprovision as one pair.
//
//  The password is validated by actually decrypting the p12 before anything is
//  written, so a typo fails here rather than sixty seconds into a sign.
//

import SwiftUI
import UniformTypeIdentifiers

struct ImportCertificateSheet: View {

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var p12URL: URL?
    @State private var profileURL: URL?
    @State private var password = ""

    @State private var pickingP12 = false
    @State private var pickingProfile = false

    @State private var errorMessage: String?
    @State private var warningMessage: String?
    @State private var isImporting = false

    private var canImport: Bool {
        p12URL != nil && profileURL != nil && !isImporting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    filePicker(title: "Certificate (.p12)",
                               systemImage: "key.fill",
                               url: p12URL) { pickingP12 = true }

                    SecureField("Certificate password", text: $password)
                        .textContentType(.password)
                } header: {
                    Text("Certificate")
                } footer: {
                    Text("Stored in the Keychain, marked this-device-only so it is never "
                       + "written to a backup or synced to iCloud.")
                }

                Section {
                    filePicker(title: "Profile (.mobileprovision)",
                               systemImage: "doc.badge.gearshape",
                               url: profileURL) { pickingProfile = true }
                } header: {
                    Text("Provisioning profile")
                }

                if let warningMessage {
                    Section {
                        Label(warningMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "xmark.octagon.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Import", action: performImport)
                        .disabled(!canImport)
                        .fontWeight(.semibold)
                }
            }
            // SwiftUI's .fileImporter proved unreliable here (see
            // DocumentPicker.swift) - a plain UIKit document picker sidesteps
            // it, and lets the type filter go back to just the real type.
            .sheet(isPresented: $pickingP12) {
                DocumentPicker(contentTypes: [.pkcs12],
                              tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                    p12URL = urls.first
                    errorMessage = nil
                }
            }
            // .data rides along with .mobileProvision: another sideloading
            // tool (AltStore, SideStore, ...) commonly declares its own UTI
            // for this extension too, and LaunchServices arbitration doesn't
            // guarantee ours wins - .p12 above doesn't need this fallback
            // since .pkcs12 is a real system type, not a custom declaration.
            .sheet(isPresented: $pickingProfile) {
                DocumentPicker(contentTypes: [.mobileProvision, .data],
                              tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                    profileURL = urls.first
                    errorMessage = nil
                }
            }
        }
    }

    // MARK: Pieces

    private func filePicker(title: String,
                            systemImage: String,
                            url: URL?,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                if let url {
                    Text(url.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("Choose")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(.primary)
    }

    // MARK: Import

    private func performImport() {
        guard let p12URL, let profileURL else { return }

        isImporting = true
        errorMessage = nil
        warningMessage = nil

        do {
            try certificates.importPair(p12URL: p12URL,
                                        password: password,
                                        profileURL: profileURL)

            if let warning = certificates.lastImportWarning {
                // Imported, but flag the mismatch rather than dismissing silently.
                warningMessage = warning
                isImporting = false
            } else {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
            isImporting = false
        }
    }
}
