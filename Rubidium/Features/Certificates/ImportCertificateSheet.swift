//
//  ImportCertificateSheet.swift
//  Rubidium
//
//  Imports a signing identity + .mobileprovision as one pair.
//
//  The identity is whatever file the user actually has - a .p12, a PEM bundle,
//  or a bare private key. Only the private key is required: when the file
//  carries no certificate, zsign takes the matching one out of the profile, so
//  nobody has to build a .p12 just to satisfy this screen.
//
//  The file is parsed before anything is written, so a wrong file or a mistyped
//  password fails here rather than sixty seconds into a sign.
//

import SwiftUI
import UniformTypeIdentifiers

struct ImportCertificateSheet: View {

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var identityURL: URL?
    @State private var profileURL: URL?
    @State private var password = ""

    @State private var pickingIdentity = false
    @State private var pickingProfile = false

    @State private var errorMessage: String?
    @State private var warningMessage: String?
    @State private var isImporting = false
    /// The identity is already stored. The files stay on screen so the warning
    /// can be read against them, but importing them again would add a second
    /// copy of the same certificate.
    @State private var didImport = false

    private var canImport: Bool {
        identityURL != nil && profileURL != nil && !isImporting && !didImport
    }

    var body: some View {
        NavStack {
            Form {
                Section {
                    filePicker(title: "Certificate (.p12)",
                               systemImage: "key.fill",
                               url: identityURL) { pickingIdentity = true }

                    // Short, because a placeholder too long for the field is
                    // shrunk to fit it, which at the accessibility sizes left
                    // it smaller than anything else on screen. The footer says
                    // when a password is needed.
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } header: {
                    Text("Certificate")
                } footer: {
                    Text("A .p12, .pem, .key or .cer holding the private key. A password is "
                       + "only needed if the file is encrypted.\n\nStored in the Keychain, "
                       + "marked this-device-only so it is never written to a backup or "
                       + "synced to iCloud.")
                }

                Section {
                    filePicker(title: "Profile (.mobileprovision)",
                               systemImage: "doc.badge.gearshape",
                               url: profileURL) { pickingProfile = true }
                } header: {
                    Text("Provisioning profile")
                } footer: {
                    Text("Also supplies the certificate when the file above is a private "
                       + "key on its own.")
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
                    Button(didImport ? "Done" : "Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Import", action: performImport)
                        .disabled(!canImport)
                        .font(.body.weight(.semibold))
                }
            }
            // SwiftUI's .fileImporter proved unreliable here (see
            // DocumentPicker.swift) - a plain UIKit document picker sidesteps it.
            //
            // .data rides along because PEM keys have no system UTI at all and
            // arrive as .pem/.key/.crt/.der, none of which LaunchServices maps
            // to .pkcs12 or .x509Certificate. The file is classified by its
            // contents at import, so widening the picker costs nothing.
            .sheet(isPresented: $pickingIdentity) {
                DocumentPicker(contentTypes: [.pkcs12, .x509Certificate, .data],
                              tintColor: UIColor(theme.accent(for: colorScheme))) { urls in
                    identityURL = urls.first
                    errorMessage = nil
                }
            }
            // .data rides along with .mobileProvision: another sideloading
            // tool (AltStore, SideStore, ...) commonly declares its own UTI
            // for this extension too, and LaunchServices arbitration doesn't
            // guarantee ours wins.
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
            // At the accessibility sizes the file name or "Choose" goes under
            // the title. Beside it, it left the title a column so narrow that
            // "Certificate" broke mid-word.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Label(title, systemImage: systemImage)
                    filePickerStatus(url: url)
                }
            } else {
                HStack {
                    Label(title, systemImage: systemImage)
                    Spacer()
                    filePickerStatus(url: url)
                }
            }
        }
        .tint(.primary)
    }

    @ViewBuilder private func filePickerStatus(url: URL?) -> some View {
        if let url {
            HStack(spacing: 6) {
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        } else {
            Text("Choose")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Import

    private func performImport() {
        guard let identityURL, let profileURL else { return }

        isImporting = true
        errorMessage = nil
        warningMessage = nil

        do {
            try certificates.importIdentity(identityURL: identityURL,
                                            password: password,
                                            profileURL: profileURL)

            if let warning = certificates.lastImportWarning {
                // Imported, but flag the mismatch rather than dismissing silently.
                warningMessage = warning
                didImport = true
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
