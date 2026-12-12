//
//  GetStarted.swift
//  Rubidium
//
//  The three things Rubidium needs before it can install anything: somewhere to
//  get apps from, a certificate to sign them with, and a way to install them.
//  First run lists them once, each step opens the real screen for it, and any
//  of them can be skipped. Settings keeps the list for later.
//

import Foundation

enum GetStartedStep: CaseIterable, Identifiable {
    case repository
    case certificate
    case installation

    var id: Self { self }
}

/// How far setup has got, read from the stores.
struct SetupState: Equatable {
    var repositoryCount: Int
    var hasUsableCertificate: Bool
    var installationReady: Bool

    func isDone(_ step: GetStartedStep) -> Bool {
        switch step {
        case .repository:   return repositoryCount > 0
        case .certificate:  return hasUsableCertificate
        case .installation: return installationReady
        }
    }

    /// The first step still to do, or nil once everything is set up.
    var nextStep: GetStartedStep? {
        GetStartedStep.allCases.first { !isDone($0) }
    }
}

enum GetStarted {

    /// Set once the list has been shown, whether it was finished or skipped,
    /// so it never comes back on its own.
    static let seenKey = "getStarted.seen"

    /// Only on a fresh install. Someone who already has a repository or a
    /// certificate has been using the app and does not need walking through it.
    static func showsOnLaunch(hasSeen: Bool, state: SetupState) -> Bool {
        !hasSeen && state.repositoryCount == 0 && !state.hasUsableCertificate
    }

    /// Fully Local is ready once this device trusts its certificate, Semi Local
    /// once it has an HTTPS endpoint. The simulator installs through
    /// sim-installd and needs neither.
    static func installationReady(method: InstallMethod,
                                  endpoint: String?,
                                  trust: TLSIdentityStore.TrustState,
                                  isSimulator: Bool) -> Bool {
        if isSimulator { return true }
        switch method {
        case .fullyLocal: return trust == .trusted
        case .semiLocal:  return InstallMethod.endpoint(from: endpoint) != nil
        }
    }

    enum InstalledNextStep: Equatable {
        /// Something is in Library waiting to be signed or installed.
        case library
        /// Repositories are set up, so the next thing is finding an app.
        case discover
        /// Nothing to find apps in yet.
        case addRepository
    }

    /// Where the empty Installed tab sends someone: to what they already have
    /// before anything that needs downloading.
    static func installedNextStep(libraryCount: Int, repositoryCount: Int) -> InstalledNextStep {
        if libraryCount > 0 { return .library }
        return repositoryCount > 0 ? .discover : .addRepository
    }

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
}
