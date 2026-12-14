//
//  DetectionMarker.swift
//  Rubidium
//
//  A way to know an app is still installed when iOS will not say.
//
//  LaunchServices returns nothing to a sideloaded app, but `canOpenURL` is
//  allowed for any scheme the asking app declares in
//  `LSApplicationQueriesSchemes`. Rubidium declares a fixed pool of marker
//  schemes, hands each app it signs one of them, and adds that scheme to the
//  app's own Info.plist at signing time. Asking whether the scheme can be
//  opened is then asking whether that app is on the device.
//
//  The pool is finite - iOS only honours 50 declared schemes - so a scheme is
//  only pending when an app is signed, held once its install is recorded, and
//  given up when the app is found gone.
//

import Foundation

enum DetectionMarker {

    /// Declared in Info.plist as `LSApplicationQueriesSchemes`; keep in step.
    static let poolSize = 50
    static let prefix = "rbm"

    static func scheme(forSlot slot: Int) -> String { "\(prefix)\(slot)" }

    private static let defaultsKey = "detectionMarker.slots"
    /// Slots written into signed apps whose install has not been recorded,
    /// oldest first, each as "slot identifier".
    private static let pendingKey = "detectionMarker.pending"

    /// The slot to write into an app being signed. It is not held until the
    /// install is recorded (`claim`): an app that is never installed must not
    /// keep one from an app that is.
    ///
    /// In order of preference: a slot nobody uses, the oldest one that is only
    /// pending, one whose owner has never been seen installed, and slot 0.
    @discardableResult
    static func slot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int {
        if let known = knownSlot(for: bundleIdentifier, defaults: defaults) { return known }

        let held = assignments(defaults)
        var waiting = pending(defaults)
        let chosen = nextSlot(held: held, pending: waiting, defaults: defaults)
        waiting.removeAll { $0.slot == chosen }
        waiting.append((chosen, bundleIdentifier))
        setPending(waiting, defaults)
        return chosen
    }

    /// Called when an install is recorded: the pending slot becomes the app's
    /// own. Whoever held it loses it, because this is the app that now answers
    /// to that scheme.
    static func claim(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        var waiting = pending(defaults)
        guard let slot = waiting.first(where: { $0.id == bundleIdentifier })?.slot else { return }
        waiting.removeAll { $0.id == bundleIdentifier }
        setPending(waiting, defaults)

        var slots = assignments(defaults)
        if let evicted = slots.first(where: { $0.value == slot })?.key {
            slots.removeValue(forKey: evicted)
            // Keeping the old owner's "seen" flag would make its marker look
            // permanently gone, and the Installed list would drop an app that
            // is still on the device.
            forgetSeen(evicted, defaults: defaults)
        }
        slots[bundleIdentifier] = slot
        defaults.set(slots, forKey: defaultsKey)
    }

    /// Stops holding an app's slot but remembers it, so the same signed IPA can
    /// still be installed later and found.
    static func unclaim(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        guard let slot = assignments(defaults)[bundleIdentifier] else { return }
        release(bundleIdentifier, defaults: defaults)
        var waiting = pending(defaults)
        waiting.removeAll { $0.slot == slot }
        waiting.append((slot, bundleIdentifier))
        setPending(waiting, defaults)
    }

    /// The slot `slot(for:)` would return, without recording anything. Used
    /// where the marker is only being previewed.
    static func peekSlot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int {
        knownSlot(for: bundleIdentifier, defaults: defaults)
            ?? nextSlot(held: assignments(defaults), pending: pending(defaults), defaults: defaults)
    }

    /// The slot an app already has, held or pending.
    static func knownSlot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int? {
        assignments(defaults)[bundleIdentifier]
            ?? pending(defaults).first(where: { $0.id == bundleIdentifier })?.slot
    }

    private static func nextSlot(held: [String: Int], pending: [(slot: Int, id: String)],
                                 defaults: UserDefaults) -> Int {
        let used = Set(held.values).union(pending.map(\.slot))
        if let free = (0..<poolSize).first(where: { !used.contains($0) }) { return free }
        if let oldest = pending.first { return oldest.slot }

        let seen = Set(defaults.stringArray(forKey: seenKey) ?? [])
        let unconfirmed = held.filter { !seen.contains($0.key) }.map(\.value)
        return unconfirmed.min() ?? 0
    }

    private static func pending(_ defaults: UserDefaults) -> [(slot: Int, id: String)] {
        (defaults.stringArray(forKey: pendingKey) ?? []).compactMap { entry in
            let parts = entry.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let slot = Int(parts[0]) else { return nil }
            return (slot, String(parts[1]))
        }
    }

    private static func setPending(_ entries: [(slot: Int, id: String)], _ defaults: UserDefaults) {
        defaults.set(entries.map { "\($0.slot) \($0.id)" }, forKey: pendingKey)
    }

    static func scheme(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> String {
        scheme(forSlot: slot(for: bundleIdentifier, defaults: defaults))
    }

    /// The scheme an app would get, without reserving it.
    static func previewScheme(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> String {
        scheme(forSlot: peekSlot(for: bundleIdentifier, defaults: defaults))
    }

    /// The slot an installed app holds.
    static func assignedSlot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int? {
        assignments(defaults)[bundleIdentifier]
    }

    /// Whether the marker has ever answered for this app. Absence only means
    /// "gone" after the app has been seen once: before that it may simply not
    /// have been installed with the marker yet (an update signed but not
    /// installed, or an app that predates markers).
    static func hasBeenSeen(_ bundleIdentifier: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: seenKey) ?? []).contains(bundleIdentifier)
    }

    static func markSeen(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        var seen = Set(defaults.stringArray(forKey: seenKey) ?? [])
        guard seen.insert(bundleIdentifier).inserted else { return }
        defaults.set(Array(seen), forKey: seenKey)
    }

    private static let seenKey = "detectionMarker.seen"

    /// Forgets an app's slot, held or pending.
    static func release(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        var waiting = pending(defaults)
        if waiting.contains(where: { $0.id == bundleIdentifier }) {
            waiting.removeAll { $0.id == bundleIdentifier }
            setPending(waiting, defaults)
        }
        var slots = assignments(defaults)
        guard slots.removeValue(forKey: bundleIdentifier) != nil else { return }
        defaults.set(slots, forKey: defaultsKey)
        forgetSeen(bundleIdentifier, defaults: defaults)
    }

    private static func forgetSeen(_ bundleIdentifier: String, defaults: UserDefaults) {
        let seen = defaults.stringArray(forKey: seenKey) ?? []
        guard seen.contains(bundleIdentifier) else { return }
        defaults.set(seen.filter { $0 != bundleIdentifier }, forKey: seenKey)
    }

    private static func assignments(_ defaults: UserDefaults) -> [String: Int] {
        (defaults.dictionary(forKey: defaultsKey) as? [String: Int]) ?? [:]
    }
}
