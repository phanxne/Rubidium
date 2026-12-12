//
//  SigningDetailScreens.swift
//  Rubidium
//
//  The screens the sign sheet pushes: one field at a time, the certificate,
//  and the entitlements swap.
//
//  Editing a name or an identifier on its own screen rather than in a text
//  field embedded in the form is what keeps the sheet itself a summary - every
//  row reads as "here is the current value", and changing one is a deliberate
//  step rather than a stray tap into a keyboard.
//

import SwiftUI

/// One editable field, on its own.
struct SigningFieldEditor: View {

    let title: String
    /// Shown greyed when the field is empty: what signing will use if the
    /// value is left alone.
    let placeholder: String
    var monospaced = false
    @Binding var text: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField(placeholder, text: $text)
                    .font(monospaced ? .callout.monospaced() : .body)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit { dismiss() }

                if !text.isEmpty {
                    Button("Reset to original", role: .destructive) { text = "" }
                }
            } footer: {
                Text("Left empty, the app keeps \(placeholder).")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Picks which certificate signs the app.
struct SigningCertificatePicker: View {

    @Binding var selection: StoredCertificate?
    var onSelect: () -> Void = {}

    @EnvironmentObject private var certificates: CertificateStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if certificates.certificates.isEmpty {
                Text("No certificates imported. Add one in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(certificates.certificates) { certificate in
                    Button {
                        selection = certificate
                        onSelect()
                        dismiss()
                    } label: {
                        // Colours are spelled out: inside a list button the
                        // hierarchical .primary and .secondary resolve to
                        // the tint, which drew the name in red.
                        AdaptiveLockup(spacing: 12) {
                            EmptyView()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.name)
                                    .foregroundStyle(Color.primary)
                                    .lockupLineLimit(1)
                                if let pattern = certificate.bundleIdentifierPattern {
                                    Text(identifier: pattern)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(Color.secondary)
                                        .lockupLineLimit(1)
                                }
                            }
                        } accessory: {
                            HStack(spacing: 12) {
                                ExpiryBadge(status: certificate.status)
                                if certificate.id == selection?.id {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                    .accessibilityAddTraits(certificate.id == selection?.id ? .isSelected : [])
                }
            }
        }
        .navigationTitle("Certificate")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The entitlements swap, which is otherwise a section inside a bigger form.
struct SigningEntitlementsScreen: View {

    @Binding var customPath: String?

    var body: some View {
        Form {
            EntitlementsSection(customPath: $customPath)
        }
        .navigationTitle("Entitlements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
