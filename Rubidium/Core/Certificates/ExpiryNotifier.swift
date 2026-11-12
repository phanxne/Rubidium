//
//  ExpiryNotifier.swift
//  Rubidium
//
//  Tells the user an expiry is coming while they are not in Rubidium.
//
//  Everything Rubidium signs stops launching when its certificate lapses, and
//  the app cannot do anything about that on its own: re-signing needs the
//  original IPA, the signature, and a trip through the system installer, and
//  the last of those needs the user. So the one thing that matters is that
//  they find out *before* it happens rather than by tapping an app that no
//  longer opens.
//
//  In-app warnings cannot do that job. The app that would show them is the one
//  the user has no reason to open until something is already broken, and by
//  then the certificate is gone. A local notification is the only channel that
//  reaches them on the day it still helps, and it needs no server, no account
//  and no background execution.
//
//  Two reminders, not a stream: two days out, which is enough time to find a
//  charger and sit through the prompts, and twelve hours out as a last call.
//  Nothing fires at the moment of expiry - by then it is news, not a warning.
//

import Combine
import Foundation
import UserNotifications

/// The slice of `UNUserNotificationCenter` this needs.
///
/// A seam rather than the concrete class: the whole feature is "something is
/// scheduled for the right moment, and nothing stale survives", which is
/// exactly what cannot be checked by looking at the screen. `UNUserNotification`
/// is a singleton with no test hooks, so it goes behind this.
protocol ExpiryNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func pendingIdentifiers() async -> [String]
    func removePending(identifiers: [String])
    func add(_ request: UNNotificationRequest) async throws
}

extension UNUserNotificationCenter: ExpiryNotificationScheduling {

    func authorizationStatus() async -> UNAuthorizationStatus {
        await notificationSettings().authorizationStatus
    }

    func pendingIdentifiers() async -> [String] {
        await pendingNotificationRequests().map(\.identifier)
    }

    func removePending(identifiers: [String]) {
        removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

@MainActor
final class ExpiryNotifier: ObservableObject {

    enum Permission: Equatable {
        /// Not asked yet. Nothing is scheduled in this state, on purpose: a
        /// permission prompt out of nowhere, before the user has installed
        /// anything, is a prompt they say no to.
        case notAsked
        case granted
        case denied
    }

    /// How far ahead each reminder fires.
    private static let leadTimes: [TimeInterval] = [48 * 3600, 12 * 3600]
    private static let identifierPrefix = "expiry."

    @Published private(set) var permission: Permission = .notAsked
    /// What is actually scheduled, so the UI can say so rather than claim it.
    @Published private(set) var scheduledCount = 0

    private let center: ExpiryNotificationScheduling

    /// The run in flight, and the arguments of the newest request made while
    /// it runs. Runs interleave at every await, so overlapping calls would
    /// zero and re-count each other and a stale run could finish last.
    private var rescheduleInFlight = false
    private var pendingRequest: (certificates: [StoredCertificate], apps: [InstalledApp])?

    init(center: ExpiryNotificationScheduling = UNUserNotificationCenter.current()) {
        self.center = center
    }

    // MARK: Permission

    func refreshPermission() async {
        switch await center.authorizationStatus() {
        case .authorized, .provisional, .ephemeral: permission = .granted
        case .denied:                                permission = .denied
        default:                                     permission = .notAsked
        }
    }

    /// Asks for permission. Only ever called from something the user tapped.
    @discardableResult
    func requestPermission() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        permission = granted ? .granted : .denied
        return granted
    }

    // MARK: Scheduling

    /// Rebuilds the pending reminders from scratch.
    ///
    /// Cheaper than reconciling: there are at most a handful of certificates,
    /// and replacing the set outright is the only way to be sure a reminder for
    /// a certificate that has since been replaced, deleted or rolled over does
    /// not survive.
    ///
    /// Calls are serialised: one made while another is running is coalesced
    /// into a single follow-up run with the newest arguments.
    func reschedule(certificates: [StoredCertificate], apps: [InstalledApp]) async {
        pendingRequest = (certificates, apps)
        guard !rescheduleInFlight else { return }
        rescheduleInFlight = true
        defer { rescheduleInFlight = false }

        while let request = pendingRequest {
            pendingRequest = nil
            await performReschedule(certificates: request.certificates, apps: request.apps)
        }
    }

    private func performReschedule(certificates: [StoredCertificate], apps: [InstalledApp]) async {
        await refreshPermission()

        let ours = await center.pendingIdentifiers().filter { $0.hasPrefix(Self.identifierPrefix) }
        center.removePending(identifiers: ours)
        var scheduled = 0
        scheduledCount = 0

        guard permission == .granted else { return }

        // Only certificates that something actually depends on. A certificate
        // with nothing signed by it can lapse without costing the user
        // anything, and a reminder about it is noise.
        var counts: [UUID: Int] = [:]
        for app in apps {
            guard let id = app.certificateID else { continue }
            counts[id, default: 0] += 1
        }

        for certificate in certificates {
            guard let count = counts[certificate.id], count > 0,
                  let expiry = certificate.expirationDate else { continue }

            for lead in Self.leadTimes {
                let fireDate = expiry.addingTimeInterval(-lead)
                // A lead time already behind us is silently skipped rather than
                // fired immediately, which is what a zero-or-negative interval
                // trigger would do.
                guard fireDate > Date() else { continue }

                let request = UNNotificationRequest(
                    identifier: Self.identifier(for: certificate, lead: lead),
                    content: Self.content(count: count, certificate: certificate, lead: lead),
                    trigger: UNTimeIntervalNotificationTrigger(
                        timeInterval: fireDate.timeIntervalSinceNow, repeats: false))

                // Counted only once the system accepted it, so the figure is
                // what is actually pending.
                if (try? await center.add(request)) != nil {
                    scheduled += 1
                }
            }
        }
        scheduledCount = scheduled
    }

    /// Drops every reminder this class owns, leaving anything else alone.
    func cancelAll() async {
        let ours = await center.pendingIdentifiers().filter { $0.hasPrefix(Self.identifierPrefix) }
        center.removePending(identifiers: ours)
        scheduledCount = 0
    }

    // MARK: Content

    private static func identifier(for certificate: StoredCertificate, lead: TimeInterval) -> String {
        "\(identifierPrefix)\(certificate.id.uuidString).\(Int(lead))"
    }

    private static func content(count: Int,
                                certificate: StoredCertificate,
                                lead: TimeInterval) -> UNMutableNotificationContent {

        let content = UNMutableNotificationContent()
        let apps = count == 1 ? "1 app" : "\(count) apps"
        let stop = count == 1 ? "stops" : "stop"
        let window = lead >= 24 * 3600 ? "in 2 days" : "in 12 hours"

        content.title = "\(apps) \(stop) working \(window)"
        // Names the certificate because a device can carry more than one, and
        // which apps are affected follows from which certificate signed them.
        content.body = "\(apps) signed with \(certificate.name) \(stop) launching when it "
                     + "expires. Re-sign \(count == 1 ? "it" : "them") in Rubidium before then."
        content.sound = .default
        return content
    }
}
