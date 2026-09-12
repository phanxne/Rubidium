//
//  AppIDBudget.swift
//  Rubidium
//
//  Two limits that are invisible until they bite, and both of them decide
//  whether a sign was worth doing before it starts.
//
//  The first is coverage. A provisioning profile names the bundle identifiers
//  it is good for, and signing something outside that range succeeds - zsign
//  has no opinion - and then fails at the install prompt with no explanation.
//  In a single manual sign that is an annoying minute; in a twelve-app
//  rollover it is twelve signatures thrown away one after another. So a queue
//  asks first.
//
//  The second is the App ID budget. A free Apple account can register ten App
//  IDs in any rolling seven days, and each new bundle identifier costs one.
//  Rubidium never registers them - it signs with a profile somebody else
//  created - so it cannot read Apple's ledger and does not pretend to. What it
//  can do is count what it has installed: every distinct identifier it put on
//  the device inside the window needed an App ID, so that count is a floor
//  under what has been spent, and the date the oldest falls out of the window
//  is when one comes back.
//
//  Re-signing the same app costs nothing - the App ID already exists - which
//  is why this counts `firstInstalledAt` and not `installedAt`. Randomised
//  identifiers are the opposite: a fresh one every time, and a fast way to
//  spend a week's worth of budget in an afternoon.
//

import Foundation

// MARK: - Coverage

extension StoredCertificate {

    /// Whether this certificate's profile covers a bundle identifier.
    ///
    /// The one place that decides it. The rule used to be written out
    /// separately wherever it was needed, which is three chances for the
    /// wildcard case to be read differently in three screens.
    func covers(bundleIdentifier: String) -> Bool {
        guard let pattern = bundleIdentifierPattern else { return false }
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") {
            return bundleIdentifier.hasPrefix(String(pattern.dropLast(1)))
        }
        return pattern == bundleIdentifier
    }

    var isWildcardProfile: Bool { bundleIdentifierPattern == "*" }

    /// Why this certificate cannot sign that identifier, in the user's words.
    /// Nil when it can.
    ///
    /// `randomised` matters because randomisation appends `.<token>` to the
    /// identifier, so what is actually signed sits one level below what was
    /// asked for. A wildcard or prefix profile still covers the result; an
    /// exact App ID stops covering it the moment the token is added, which is
    /// the case most likely to be missed.
    func coverageProblem(for bundleIdentifier: String, randomised: Bool = false) -> String? {
        let effective = randomised ? bundleIdentifier + "." + Self.tokenPlaceholder
                                   : bundleIdentifier
        guard !covers(bundleIdentifier: effective) else { return nil }

        guard let pattern = bundleIdentifierPattern else {
            return "\(name) has no provisioning profile, so nothing signed with it will install."
        }
        if randomised, !pattern.hasSuffix("*") {
            return "Random Bundle ID adds to the identifier, and the profile covers \(pattern) "
                 + "exactly. Turn it off, or sign with a wildcard profile."
        }
        if pattern.hasSuffix(".*") {
            return "\(bundleIdentifier) is outside the profile's \(pattern) range."
        }
        return "The profile only covers \(pattern). Signing will succeed but the app will "
             + "not install."
    }

    /// Stands in for the random token when asking whether a randomised
    /// identifier would still be covered. Any non-empty segment answers the
    /// same question; see `IPAMutator.resolvedBundleIdentifier`.
    private static let tokenPlaceholder = "token"
}

// MARK: - Budget

/// What a certificate can sign, and what registering more of it would cost.
struct AppIDBudget: Equatable {

    /// Apple's limit for a free account: ten App IDs in any rolling seven days.
    /// A paid account has no practical limit, which is why this is only ever
    /// presented as the free-account figure rather than as the truth.
    static let freeAccountLimit = 10
    static let window: TimeInterval = 7 * 24 * 3600

    /// Distinct bundle identifiers first installed inside the window.
    let spent: Int
    /// When the oldest of those leaves the window, freeing one.
    let nextFreesUp: Date?

    var remaining: Int { max(0, Self.freeAccountLimit - spent) }
    var isExhausted: Bool { remaining == 0 }

    /// Counts what Rubidium put on the device inside the window.
    ///
    /// A floor, not a total: an App ID registered through Xcode or another
    /// sideloader spends from the same allowance and is invisible here. The UI
    /// says so rather than presenting this as Apple's number.
    static func spent(on apps: [InstalledApp], now: Date = Date()) -> AppIDBudget {
        let cutoff = now.addingTimeInterval(-window)

        // Earliest first-install per identifier, so an app re-installed twice
        // inside the window is still one App ID.
        var firstSeen: [String: Date] = [:]
        for app in apps {
            // A row with no recorded first install predates the field; its App
            // ID was registered before anything this window can see.
            guard let first = app.firstInstalledAt, first > cutoff else { continue }
            if let existing = firstSeen[app.bundleIdentifier], existing <= first { continue }
            firstSeen[app.bundleIdentifier] = first
        }

        return AppIDBudget(spent: firstSeen.count,
                           nextFreesUp: firstSeen.values.min()?.addingTimeInterval(window))
    }
}

// MARK: - What a certificate can take over

/// How a rollover would go with a given certificate, before it is run.
struct CertificateCoverage: Equatable {

    let covered: [InstalledApp]
    let uncovered: [InstalledApp]

    var isComplete: Bool { uncovered.isEmpty }

    static func of(_ certificate: StoredCertificate, over apps: [InstalledApp]) -> Self {
        var covered: [InstalledApp] = []
        var uncovered: [InstalledApp] = []
        for app in apps {
            if certificate.covers(bundleIdentifier: app.bundleIdentifier) {
                covered.append(app)
            } else {
                uncovered.append(app)
            }
        }
        return CertificateCoverage(covered: covered, uncovered: uncovered)
    }

    /// The line to put in front of somebody about to start a batch. Nil when
    /// there is nothing to warn about.
    func warning(certificateName: String) -> String? {
        guard !uncovered.isEmpty else { return nil }
        if covered.isEmpty {
            return "\(certificateName) covers none of these apps. They will sign, and none of "
                 + "them will install."
        }
        let count = uncovered.count
        return "\(certificateName) covers \(covered.count) of \(covered.count + count). "
             + "\(count) app\(count == 1 ? "" : "s") will sign but not install - "
             + "\(count == 1 ? "its identifier is" : "their identifiers are") outside the "
             + "profile."
    }
}
