//
//  CertificatesView.swift
//  Crucible
//

import SwiftUI

struct CertificatesView: View {

    @EnvironmentObject private var certificates: CertificateStore
    @State private var importing = false

    var body: some View {
        Group {
            if certificates.certificates.isEmpty {
                EmptyStateView(icon: "checkmark.seal",
                               title: "No certificates",
                               message: "Import a .p12 and its .mobileprovision to start signing.") {
                    Button("Import certificate") { importing = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    Section {
                        ForEach(certificates.certificates) { certificate in
                            NavigationLink {
                                CertificateDetailView(certificate: certificate)
                            } label: {
                                CertificateRow(certificate: certificate)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    certificates.delete(certificate)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        Text("The default certificate is preselected when signing. "
                           + "Tap one to make it the default.")
                    }
                }
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { importing = true } label: {
                    Label("Import", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $importing) {
            ImportCertificateSheet()
        }
    }
}

struct CertificateRow: View {
    let certificate: StoredCertificate

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: certificate.isDefault ? "checkmark.seal.fill" : "seal")
                .font(.title3)
                .foregroundStyle(certificate.isDefault ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(certificate.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                if let appIdentifier = certificate.appIdentifier {
                    Text(appIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()
            ExpiryBadge(status: certificate.status)
        }
        .padding(.vertical, 3)
    }
}
