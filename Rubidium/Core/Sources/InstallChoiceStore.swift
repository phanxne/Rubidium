//
//  InstallChoiceStore.swift
//  Rubidium
//
//  What the user chose last time they installed an app.
//
//  One bundle identifier is routinely dozens of separately curated mods across
//  several repositories - 382 of them for Instagram in the repository this was
//  developed against - so every Get has to ask which one. Asking is right. What
//  is wrong is asking as though the question had never come up before: the mod
//  someone picked in March is overwhelmingly the mod they want in April, and
//  re-deriving the default from "whichever listing you happened to tap"
//  discards an answer they already gave.
//
//  So the sheet still opens and the choice is still theirs. It just opens on
//  what they picked last time.
//
//  Deliberately not stored per version. A remembered version would pin the app
//  to a build that ages out, and "update everything" would then reinstall what
//  is already there. What is worth remembering is the *mod* - the repository
//  and the publisher - which is a lasting preference; which build of it to take
//  is a question with a right answer at any given moment, and that answer is
//  the newest compatible one.
//

import Foundation

/// A remembered answer to "which build of this app?".
struct InstallChoice: Codable, Equatable {
    /// Repository name, as `BrowseApp.sourceName` reports it.
    let sourceName: String
    /// `ModGroup.key`. Deliberately the key and not the display name: a
    /// mod's name follows its newest build, so a remembered name stops
    /// matching the moment the mod publishes a build that spells itself
    /// differently - which is the one thing this must survive.
    let modKey: String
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
    func remember(bundleIdentifier: String, sourceName: String, modKey: String) {
        guard !bundleIdentifier.isEmpty, !sourceName.isEmpty else { return }
        choices[bundleIdentifier] = InstallChoice(sourceName: sourceName,
                                                  modKey: modKey,
                                                  chosenAt: Date())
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

// MARK: - Resolving against the current catalogue

extension InstallChoice {

    /// The newest compatible build of the remembered mod, as the repositories
    /// stand right now.
    ///
    /// Returns nil when the mod is gone - a repository removed, a publisher
    /// who stopped - which is the caller's cue to ask again rather than to
    /// substitute somebody else's build silently.
    func resolve(in groups: [ModGroup]) -> ModBuild? {
        guard let group = groups.first(where: {
            $0.repoName == sourceName && $0.key == modKey
        }) else { return nil }

        return group.defaultBuild
    }
}
