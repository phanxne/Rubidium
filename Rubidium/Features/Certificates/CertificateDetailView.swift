//
//  CertificateDetailView.swift
//  Rubidium
//

import SwiftUI

struct CertificateDetailView: View {

    let certificate: StoredCertificate

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var installed: InstalledStore
    @Environment(\.dismiss) private var dismiss

    @State private var profile: ProvisioningProfile?
    @State private var loadError: String?
    @State private var confirmingDelete = false

    var body: some View {
        List {
            statusSection
            identitySection
            appIDSection

            if let profile {
                deviceSection(profile)
                entitlementsSection(profile)
            }

            if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Label("Delete certificate", systemImage: "trash")
                }
            }
        }
        .navigationTitle("Certificate")
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .confirmationDialog("Delete this certificate?",
                            isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                certificates.delete(certificate)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The certificate and its password will be removed from the Keychain. "
               + "Apps already signed with it keep working until it expires.")
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            HStack {
                Text("Status")
                    .foregroundStyle(.secondary)
                Spacer()
                ExpiryBadge(status: certificate.status)
            }

            if let expiration = certificate.expirationDate {
                DetailRow(label: "Expires",
                          value: expiration.formatted(date: .abbreviated, time: .shortened))
            }

            if !certificate.isDefault {
                Button("Make default") {
                    certificates.setDefault(certificate)
                }
            } else {
                Label("Default certificate", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            }
        } header: {
            Text(certificate.name)
        }
    }

    private var identitySection: some View {
        Section("Identity") {
            if let appIdentifier = certificate.appIdentifier {
                DetailRow(label: "App ID", value: appIdentifier, monospaced: true)
            }
            if let pattern = certificate.bundleIdentifierPattern {
                DetailRow(label: "Covers", value: pattern, monospaced: true)
            }
            if let team = certificate.teamIdentifier {
                DetailRow(label: "Team", value: team, monospaced: true)
            }
            DetailRow(label: "Imported",
                      value: certificate.createdAt.formatted(date: .abbreviated, time: .omitted))
        }
    }

    /// What this certificate can take on, and what more of it would cost.
    ///
    /// Both halves are things people find out the hard way otherwise: that a
    /// profile covering one App ID cannot carry a library of twelve apps, and
    /// that a free account runs out of new identifiers after ten in a week.
    private var appIDSection: some View {
        let coverage = CertificateCoverage.of(certificate, over: installed.apps)
        let budget = AppIDBudget.spent(on: installed.apps)

        return Section {
            if certificate.isWildcardProfile {
                Label("Covers any bundle identifier", systemImage: "asterisk")
                    .font(.callout)
            } else {
                DetailRow(label: "Installed apps covered",
                          value: "\(coverage.covered.count) of \(installed.apps.count)")
            }

            DetailRow(label: "New identifiers this week",
                      value: "\(budget.spent) of \(AppIDBudget.freeAccountLimit)")

            if let frees = budget.nextFreesUp, budget.spent > 0 {
                DetailRow(label: "Next one frees up",
                          value: frees.formatted(date: .abbreviated, time: .omitted))
            }

            if let warning = coverage.warning(certificateName: certificate.name) {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("App IDs")
        } footer: {
            Text("A free Apple account can register ten App IDs in any seven days, and every "
               + "new bundle identifier costs one. Re-signing an app you already have costs "
               + "nothing.\n\n"
               + "This counts what Rubidium installed, so it is a floor rather than a total - "
               + "identifiers registered through Xcode or another sideloader spend from the "
               + "same allowance and cannot be seen from here.")
        }
    }

    private func deviceSection(_ profile: ProvisioningProfile) -> some View {
        Section {
            if profile.provisionsAllDevices {
                Label("Provisions all devices", systemImage: "infinity")
                    .font(.callout)
            } else if let devices = profile.provisionedDevices {
                DetailRow(label: "Registered devices", value: "\(devices.count)")
            } else {
                Text("No device list in this profile.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !profile.platforms.isEmpty {
                DetailRow(label: "Platforms", value: profile.platforms.joined(separator: ", "))
            }
        } header: {
            Text("Provisioning")
        } footer: {
            if let devices = profile.provisionedDevices, !devices.isEmpty {
                Text("Apps signed with this profile install only on the \(devices.count) "
                   + "device\(devices.count == 1 ? "" : "s") registered to it.")
            }
        }
    }

    private func entitlementsSection(_ profile: ProvisioningProfile) -> some View {
        Section {
            let keys = profile.interestingEntitlementKeys
            if keys.isEmpty {
                Text("No entitlements beyond the defaults.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }

            NavigationLink {
                ProfileEntitlementsView(profile: profile, title: certificate.name)
            } label: {
                Label("Values and export", systemImage: "list.bullet.rectangle")
            }
        } header: {
            Text("Entitlements")
        } footer: {
            Text("These are applied to every app signed with this profile, replacing "
               + "whatever the original app declared. Capabilities the profile does not "
               + "grant will stop working.")
        }
    }

    // MARK: Loading

    private func load() {
        do {
            profile = try certificates.profile(for: certificate)
        } catch {
            loadError = "The provisioning profile could not be re-read: \(error.localizedDescription)"
        }
    }
}
