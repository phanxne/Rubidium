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

            // Only where it has something to say. A paid certificate with a
            // wildcard profile has no coverage to warn about and no App ID
            // allowance worth counting, and a section that always reads "fine"
            // teaches people to skip it.
            if showsAppIDSection {
                appIDSection
            }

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

    /// Only for a free account's profile - see
    /// `ProvisioningProfile.isPersonalTeam`. A paid profile has no practical
    /// App ID limit, so there is nothing here worth a section.
    private var showsAppIDSection: Bool {
        profile?.isPersonalTeam == true
    }

    /// What registering more identifiers would cost.
    ///
    /// Something people find out the hard way otherwise: a free account runs
    /// out of new identifiers after ten in a week, and the tenth is usually
    /// discovered on the day it matters.
    ///
    /// Says nothing about which apps this profile "covers". The profile's App
    /// ID and a signed app's bundle identifier do not have to match - see the
    /// note on `AppIDBudget` - so there is nothing to report.
    private var appIDSection: some View {
        let budget = AppIDBudget.spent(on: installed.apps)

        return Section {
            DetailRow(label: "New identifiers this week",
                      value: "\(budget.spent) of \(AppIDBudget.freeAccountLimit)")

            if let frees = budget.nextFreesUp, budget.spent > 0 {
                DetailRow(label: "Next one frees up",
                          value: frees.formatted(date: .abbreviated, time: .omitted))
            }
        } header: {
            Text("App IDs")
        } footer: {
            Text("This profile lasts a week, which is a free Apple account. Such an account "
               + "can register ten App IDs in any seven days and hold three apps at a time, "
               + "and every new bundle identifier costs one of the ten. Re-signing an app "
               + "you already have costs nothing.\n\n"
               + "The count is what Rubidium installed, so it is a floor rather than a "
               + "total - identifiers registered through Xcode or another sideloader spend "
               + "from the same allowance and cannot be seen from here.")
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
