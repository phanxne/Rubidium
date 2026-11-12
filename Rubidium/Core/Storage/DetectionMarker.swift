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
//  assigned per bundle identifier and released when its app is found gone.
//

import Foundation

enum DetectionMarker {

    /// Declared in Info.plist as `LSApplicationQueriesSchemes`; keep in step.
    static let poolSize = 50
    static let prefix = "rbm"

    static func scheme(forSlot slot: Int) -> String { "\(prefix)\(slot)" }

    private static let defaultsKey = "detectionMarker.slots"

    /// The slot for a bundle identifier, assigning the lowest free one on first
    /// use. When the pool is full a slot is recycled: one whose owner has never
    /// been seen installed is preferred, since that owner was only ever signed
    /// (a random-ID run, a failed or abandoned install) and loses nothing,
    /// falling back to slot 0 only when every owner is confirmed installed.
    @discardableResult
    static func slot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int {
        var slots = assignments(defaults)
        if let existing = slots[bundleIdentifier] { return existing }

        let chosen = nextSlot(in: slots, defaults: defaults)
        if let evicted = slots.first(where: { $0.value == chosen })?.key {
            slots.removeValue(forKey: evicted)
            // The scheme now belongs to someone else. Keeping the old owner's
            // "seen" flag would make its marker look permanently gone, and the
            // Installed list would drop an app that is still on the device.
            forgetSeen(evicted, defaults: defaults)
        }
        slots[bundleIdentifier] = chosen
        defaults.set(slots, forKey: defaultsKey)
        return chosen
    }

    /// The slot `slot(for:)` would return, without assigning or evicting
    /// anything. Used where the marker is only being previewed.
    static func peekSlot(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> Int {
        let slots = assignments(defaults)
        return slots[bundleIdentifier] ?? nextSlot(in: slots, defaults: defaults)
    }

    private static func nextSlot(in slots: [String: Int], defaults: UserDefaults) -> Int {
        let used = Set(slots.values)
        if let free = (0..<poolSize).first(where: { !used.contains($0) }) { return free }

        let seen = Set(defaults.stringArray(forKey: seenKey) ?? [])
        let unconfirmed = slots.filter { !seen.contains($0.key) }.map(\.value)
        return unconfirmed.min() ?? 0
    }

    static func scheme(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> String {
        scheme(forSlot: slot(for: bundleIdentifier, defaults: defaults))
    }

    /// The scheme an app would get, without reserving it.
    static func previewScheme(for bundleIdentifier: String, defaults: UserDefaults = .standard) -> String {
        scheme(forSlot: peekSlot(for: bundleIdentifier, defaults: defaults))
    }

    /// The slot already given to an app, without assigning one.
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

    static func release(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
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
