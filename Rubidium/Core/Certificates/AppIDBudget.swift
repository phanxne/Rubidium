//
//  AppIDBudget.swift
//  Rubidium
//
//  A limit that is invisible until it bites.
//
//  A free Apple account can register ten App IDs in any rolling seven days, and
//  each new bundle identifier costs one. Rubidium never registers them - it
//  signs with a profile somebody else created - so it cannot read Apple's
//  ledger and does not pretend to. What it can do is count what it has
//  installed: every distinct identifier it put on the device inside the window
//  needed an App ID, so that count is a floor under what has been spent, and
//  the date the oldest falls out of the window is when one comes back.
//
//  Re-signing the same app costs nothing - the App ID already exists - which
//  is why this counts `firstInstalledAt` and not `installedAt`. Randomised
//  identifiers are the opposite: a fresh one every time, and a fast way to
//  spend a week's worth of budget in an afternoon.
//
//  This file used to carry a second rule as well - whether a profile's App ID
//  "covers" a given bundle identifier, used to refuse signatures in advance.
//  It was wrong, and it is gone. See the note on `AppIDBudget` below.
//

import Foundation

// MARK: - Budget

/// What registering more identifiers would cost.
///
/// Deliberately says nothing about whether a profile can sign a given
/// identifier. An earlier version of this file did, and refused any signature
/// whose bundle identifier did not match the profile's App ID - on the
/// reasoning that iOS must reject the mismatch at install time. It does not.
/// A profile with an exact App ID signs apps under their own identifiers
/// perfectly well; the `application-identifier` entitlement and the app's
/// `CFBundleIdentifier` are allowed to disagree, and every other on-device
/// installer relies on exactly that. The rule turned a working install path
/// into a refusal, so it is gone rather than downgraded to a warning: a
/// warning about something that is not a problem is still noise.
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
