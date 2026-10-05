//
//  InstallChoiceStore.swift
//  Rubidium
//
//  Which source the user took an app from last time.
//
//  One bundle identifier is routinely dozens of separately curated builds
//  across several repositories, so every Get has to ask. Asking is right. What
//  is wrong is asking as though the question had never come up before: the
//  source someone picked in March is overwhelmingly the source they want in
//  April.
//
//  Deliberately not stored per version. A remembered version would pin the app
//  to a build that ages out, and "update everything" would then reinstall what
//  is already there. The source is a lasting preference; which version to take
//  has a right answer at any given moment, and that is the highest one.
//

import Foundation

/// A remembered answer to "which source for this app?".
struct InstallChoice: Codable, Equatable {
    /// Repository name, as `BrowseApp.sourceName` reports it.
    let sourceName: String
    let chosenAt: Date
}

@MainActor
final class InstallChoiceStore: ObservableObject {

    private static let defaultsKey = "install.choices.byBundleIdentifier"

    @Published private(set) var choices: [String: InstallChoice] = [:]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choices = Self.load(from: defaults)
    }

    func choice(forBundleIdentifier bundleIdentifier: String) -> InstallChoice? {
        choices[bundleIdentifier]
    }

    /// Records what was actually downloaded.
    ///
    /// Called at the point of download rather than when the picker's rows
    /// change, so browsing through the options without taking one leaves no
    /// trace - a preference is what someone acted on, not what they looked at.
    func remember(bundleIdentifier: String, sourceName: String) {
        guard !bundleIdentifier.isEmpty, !sourceName.isEmpty else { return }
        choices[bundleIdentifier] = InstallChoice(sourceName: sourceName, chosenAt: Date())
        save()
    }

    func forget(bundleIdentifier: String) {
        guard choices.removeValue(forKey: bundleIdentifier) != nil else { return }
        save()
    }

    func forgetAll() {
        choices.removeAll()
        save()
    }

    // MARK: Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(choices) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func load(from defaults: UserDefaults) -> [String: InstallChoice] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: InstallChoice].self, from: data)
        else { return [:] }
        return decoded
    }
}
