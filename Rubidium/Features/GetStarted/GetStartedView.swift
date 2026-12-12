//
//  GetStartedView.swift
//  Rubidium
//
//  The setup list: shown once as a sheet on a fresh install, and from Settings
//  while anything on it is left to do. Each row opens the screen that does the
//  step, so setting up is the same as using the app, not a tour of it.
//

import SwiftUI

/// The list on its own, for pushing from Settings.
struct GetStartedView: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var tls: TLSIdentityStore

    @AppStorage(InstallMethod.defaultsKey) private var methodRaw = InstallMethod.fullyLocal.rawValue
    @AppStorage(InstallMethod.manifestEndpointKey) private var manifestEndpoint = ""

    @State private var addingRepository = false
    @State private var importingCertificate = false

    private var method: InstallMethod { InstallMethod(rawValue: methodRaw) ?? .fullyLocal }

    private var state: SetupState {
        SetupState(sources: sources, certificates: certificates, tls: tls,
                   method: method, endpoint: manifestEndpoint)
    }

    var body: some View {
        List {
            Section {
                ForEach(GetStartedStep.allCases) { step in
                    row(for: step)
                }
            } footer: {
                Text("Rubidium needs these before it can install an app. Each one can be done "
                   + "now or later, and this list stays in Settings until they are.")
            }
        }
        .navigationTitle("Get Started")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingRepository) { AddSourceSheet() }
        .background(EmptyView().sheet(isPresented: $importingCertificate) { ImportCertificateSheet() })
    }

    @ViewBuilder private func row(for step: GetStartedStep) -> some View {
        let done = state.isDone(step)
        switch step {
        case .repository:
            Button { addingRepository = true } label: { label(for: step, done: done) }
        case .certificate:
            Button { importingCertificate = true } label: { label(for: step, done: done) }
        case .installation:
            NavigationLink {
                InstallationSettingsView()
            } label: {
                label(for: step, done: done)
            }
        }
    }

    private func label(for step: GetStartedStep, done: Bool) -> some View {
        HStack(spacing: 12) {
            SettingsIconTile(symbol: symbol(for: step), tile: tile(for: step))
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: step))
                    .foregroundStyle(Color.primary)
                Text(detail(for: step, done: done))
                    .font(.footnote)
                    // Color.secondary, not .secondary: inside a Button the
                    // hierarchical style is drawn from the tint and came out red.
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Done")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func title(for step: GetStartedStep) -> String {
        switch step {
        case .repository:   return "Add a Repository"
        case .certificate:  return "Import a Certificate"
        case .installation: return "Set Up Installing"
        }
    }

    private func detail(for step: GetStartedStep, done: Bool) -> String {
        switch step {
        case .repository:
            let count = sources.sources.count
            return done ? "\(count) \(count == 1 ? "repository" : "repositories") added."
                        : "The apps in Discover come from repositories you add."
        case .certificate:
            return done ? "Ready to sign apps."
                        : "Your certificate and its provisioning profile sign each app."
        case .installation:
            if done { return "Ready to install apps." }
            switch method {
            case .fullyLocal: return "Trust this device's install certificate once."
            case .semiLocal:  return "Enter the endpoint that serves install manifests."
            }
        }
    }

    private func symbol(for step: GetStartedStep) -> String {
        switch step {
        case .repository:   return CompatibleSymbol.name("globe.desk")
        case .certificate:  return "checkmark.seal.fill"
        case .installation: return "arrow.down.circle.fill"
        }
    }

    private func tile(for step: GetStartedStep) -> Color {
        switch step {
        case .repository:   return .blue
        case .certificate:  return .green
        case .installation: return .orange
        }
    }
}

/// The list as first run shows it, with a way out that is not "Done" until
/// everything is.
struct GetStartedSheet: View {

    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var tls: TLSIdentityStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage(InstallMethod.defaultsKey) private var methodRaw = InstallMethod.fullyLocal.rawValue
    @AppStorage(InstallMethod.manifestEndpointKey) private var manifestEndpoint = ""

    private var isComplete: Bool {
        SetupState(sources: sources, certificates: certificates, tls: tls,
                   method: InstallMethod(rawValue: methodRaw) ?? .fullyLocal,
                   endpoint: manifestEndpoint)
            .nextStep == nil
    }

    var body: some View {
        NavStack {
            GetStartedView()
                // The conditions sit inside the items: an `if` between
                // toolbar items needs iOS 16.
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if !isComplete {
                            Button("Not Now") { dismiss() }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isComplete {
                            Button("Done") { dismiss() }
                        }
                    }
                }
        }
    }
}

extension SetupState {
    /// Read from the live stores and the install settings.
    @MainActor
    init(sources: SourceStore, certificates: CertificateStore, tls: TLSIdentityStore,
         method: InstallMethod, endpoint: String?) {
        self.init(repositoryCount: sources.sources.count,
                  hasUsableCertificate: certificates.hasUsableCertificate,
                  installationReady: GetStarted.installationReady(method: method,
                                                                  endpoint: endpoint,
                                                                  trust: tls.trustState,
                                                                  isSimulator: GetStarted.isSimulator))
    }
}

extension CertificateStore {
    /// A stored certificate that has not expired, so something could be
    /// signed right now.
    var hasUsableCertificate: Bool {
        certificates.contains { certificate in
            if case .expired = certificate.status { return false }
            return true
        }
    }
}
