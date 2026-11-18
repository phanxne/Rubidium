//
//  Preferences.swift
//  Rubidium
//
//  The switches that change what the app *is*, rather than what it looks like.
//
//  Appearance settings live on `ThemeManager`. These are different in kind:
//  each one turns a whole subsystem off, or swaps it for a simpler one, and
//  the app is expected to behave visibly differently afterwards. Keeping them
//  apart from the accent and the colour scheme is what stops "Appearance" from
//  quietly becoming the screen where everything lives.
//

import Foundation

@MainActor
final class Preferences: ObservableObject {

    private enum Key {
        static let appStoreInfo   = "prefs.disablesAppStoreInfo"
        static let dumbMode       = "prefs.dumbMode"
        static let unifiedInstall = "prefs.unifiedInstall"
        static let keepsOriginals = "prefs.keepsOriginals"
        // Read by `BackgroundStager` straight from `UserDefaults`: a launch
        // into the background has no scene and so no `Preferences` instance.
        static let backgroundStaging = "prefs.backgroundStaging"
        // Read the same way by `Haptics`, which has no `Preferences` to reach.
        static let haptics = "prefs.haptics"
        static let categoryOrder = "prefs.discoverCategoryOrder"
        static let hiddenCategories = "prefs.discoverHiddenCategories"
    }

    /// Stops every lookup against Apple's public endpoints: genres, ratings,
    /// names, artwork and charts.
    ///
    /// What is left is what the repositories themselves publish, which is what
    /// a sideloading app is really about - the App Store data is a courtesy
    /// layer over it. With this on, an app is called what its repo called it
    /// and categorised by the keyword guess, no request leaves the device for
    /// anything but the repositories and the downloads themselves, and the
    /// sections of Discover that exist only to rank by App Store data stop
    /// appearing rather than showing an arbitrary order.
    @Published var disablesAppStoreInfo: Bool {
        didSet { defaults.set(disablesAppStoreInfo, forKey: Key.appStoreInfo) }
    }

    /// Every listing on its own, grouped by nothing.
    ///
    /// Rubidium's default model treats a bundle identifier as the app and the
    /// listings under it as versions of it, which is what makes one Instagram
    /// row stand for three hundred builds. That is the right model for
    /// choosing, and the wrong one for someone who knows exactly which file
    /// they came for. In this mode Discover becomes Sources, a source is a
    /// flat list of its own listings, and Get downloads the listing that was
    /// tapped with no configuration step in between.
    @Published var isDumbMode: Bool {
        didSet { defaults.set(isDumbMode, forKey: Key.dumbMode) }
    }

    /// One row per app in the library instead of an imported file and a signed
    /// copy of it.
    @Published var usesUnifiedInstall: Bool {
        didSet { defaults.set(usesUnifiedInstall, forKey: Key.unifiedInstall) }
    }

    /// Whether a downloaded IPA is kept after something has been signed from
    /// it.
    ///
    /// Kept, by default. Re-signing needs the original - it is what a
    /// certificate rollover reads, and without it every expiry means
    /// re-downloading every app, which is the slow half of the job and the
    /// half that needs a network. Deleting them is a way to reclaim space, not
    /// a consequence of any other setting; see the note on
    /// `LibraryStore.keepsOriginals`.
    @Published var keepsOriginals: Bool {
        didSet { defaults.set(keepsOriginals, forKey: Key.keepsOriginals) }
    }

    /// Whether apps on a lapsing certificate are re-signed without being
    /// asked, ready for the user to install when they next open Rubidium.
    ///
    /// Only ever signs; downloading is left to the foreground, where a build
    /// that turns out to differ from the installed one can be pointed out. See
    /// `BackgroundStager`.
    @Published var stagesInBackground: Bool {
        didSet {
            defaults.set(stagesInBackground, forKey: Key.backgroundStaging)
            BackgroundStager.shared.scheduleIfNeeded()
        }
    }

    /// Whether an install that finishes taps to say so.
    ///
    /// Only task outcomes play one - see `Haptics` - so this is a handful of
    /// taps a day rather than a texture over the whole interface. Switchable
    /// because haptics should always be, and because somebody signing a batch
    /// should be able to stop it buzzing once per app.
    @Published var playsHaptics: Bool {
        didSet { defaults.set(playsHaptics, forKey: Key.haptics) }
    }

    /// The order of the category chips at the top of Discover. Names not in it
    /// follow in the default order.
    @Published var categoryOrder: [String] {
        didSet { defaults.set(categoryOrder, forKey: Key.categoryOrder) }
    }

    /// Categories the user has switched off in the chip row.
    @Published var hiddenCategories: Set<String> {
        didSet { defaults.set(Array(hiddenCategories), forKey: Key.hiddenCategories) }
    }

    /// Every category the chip row can show, in the order it will show them:
    /// the user's order first, then whatever else exists in the default order.
    var orderedCategories: [String] {
        let known = CategoryStyle.defaultOrder
        let saved = categoryOrder.filter { known.contains($0) }
        return saved + known.filter { !saved.contains($0) }
    }

    /// The chips to show for the categories a catalogue actually has: ordered
    /// by the user's order, empty ones dropped by the caller, hidden ones
    /// removed here. Categories outside the known list follow by size.
    func chipCategories<T>(_ buckets: [T], name: (T) -> String, count: (T) -> Int) -> [T] {
        let rank = Dictionary(uniqueKeysWithValues: orderedCategories.enumerated().map { ($1, $0) })
        return buckets
            .filter { !hiddenCategories.contains(name($0)) && name($0) != "Other" }
            .sorted {
                let a = rank[name($0)] ?? Int.max, b = rank[name($1)] ?? Int.max
                return a != b ? a < b : count($0) > count($1)
            }
    }

    func resetCategories() {
        categoryOrder = []
        hiddenCategories = []
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.disablesAppStoreInfo = defaults.bool(forKey: Key.appStoreInfo)
        self.isDumbMode = defaults.bool(forKey: Key.dumbMode)
        self.usesUnifiedInstall = defaults.bool(forKey: Key.unifiedInstall)
        // Defaults to true rather than to `bool(forKey:)`'s false: the safe
        // value is the one that keeps a file, and an install from before this
        // setting existed should not lose its original on the next signature.
        self.keepsOriginals = defaults.object(forKey: Key.keepsOriginals) as? Bool ?? true
        self.stagesInBackground = defaults.object(forKey: Key.backgroundStaging) as? Bool ?? true
        self.playsHaptics = defaults.object(forKey: Key.haptics) as? Bool ?? true
        self.categoryOrder = defaults.stringArray(forKey: Key.categoryOrder) ?? []
        self.hiddenCategories = Set(defaults.stringArray(forKey: Key.hiddenCategories) ?? [])
    }
}
