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
    @Environment(\.dismiss) private var dismiss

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
            // Single-selection .fileImporter can silently fail to respond to
            // a tap on some iOS versions; multi-select (with its explicit
            // "Open" confirm) is the reliable workaround. Only the first
            // file picked is used in both cases.
            .fileImporter(isPresented: $pickingP12,
                          allowedContentTypes: [.pkcs12, .data],
                          allowsMultipleSelection: true) { result in
                p12URL = (try? result.get())?.first
                errorMessage = nil
            }
            .fileImporter(isPresented: $pickingProfile,
                          allowedContentTypes: [.mobileProvision, .data],
                          allowsMultipleSelection: true) { result in
                profileURL = (try? result.get())?.first
                errorMessage = nil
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
