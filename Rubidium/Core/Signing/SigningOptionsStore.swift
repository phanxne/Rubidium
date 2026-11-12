//
//  SigningOptionsStore.swift
//  Rubidium
//
//  Where signing options are remembered.
//
//  Three layers, resolved in this order:
//
//      per-app override  ->  global defaults
//
//  plus named presets, which are copied into one of those rather than being
//  referenced. A preset is a starting point, not a live link: editing "Tweaked"
//  should not silently change the settings of ten apps that were signed with it
//  months ago.
//
//  Overrides are keyed by bundle identifier rather than library item ID so they
//  survive deleting and re-downloading an app - which is exactly what happens
//  when a certificate expires and the original was cleaned up.
//

import Combine
import Foundation

struct SigningPreset: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var options: SigningOptions
    var createdAt = Date()
}

@MainActor
final class SigningOptionsStore: ObservableObject {

    @Published private(set) var defaults: SigningOptions = .default
    @Published private(set) var presets: [SigningPreset] = []
    /// Keyed by bundle identifier.
    @Published private(set) var overrides: [String: SigningOptions] = [:]

    private var defaultsURL: URL  { Paths.options.appendingPathComponent("defaults.json") }
    private var presetsURL: URL   { Paths.options.appendingPathComponent("presets.json") }
    private var overridesURL: URL { Paths.options.appendingPathComponent("overrides.json") }

    private var replacementObserver: NSObjectProtocol?

    init() {
        reload()

        // A catalog tweak that arrives as a newer build gets a new ID. Without
        // following that, every saved option set keeps pointing at the old ID
        // and a sign quietly drops the tweak.
        replacementObserver = NotificationCenter.default.addObserver(
            forName: TweakStore.didReplaceTweakNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let old = note.userInfo?[TweakStore.oldIDKey] as? UUID,
                  let new = note.userInfo?[TweakStore.newIDKey] as? UUID else { return }
            Task { @MainActor in self?.replaceTweak(old: old, with: new) }
        }
    }

    deinit {
        if let replacementObserver { NotificationCenter.default.removeObserver(replacementObserver) }
    }

    // MARK: Reading

    func reload() {
        // A corrupt or older file falls back rather than throwing: losing a
        // preferences file should never stop the app from signing.
        defaults  = read(defaultsURL, as: SigningOptions.self) ?? .default
        presets   = read(presetsURL, as: [SigningPreset].self) ?? []
        overrides = read(overridesURL, as: [String: SigningOptions].self) ?? [:]
    }

    /// The options to start from for the given app.
    func options(forBundleIdentifier bundleIdentifier: String?) -> SigningOptions {
        guard let bundleIdentifier, let override = overrides[bundleIdentifier] else {
            return defaults
        }
        return override
    }

    /// When the options a signature would use last changed.
    ///
    /// Read off the files rather than tracked in memory, so it survives a
    /// launch and costs nothing to maintain. What it is for: deciding whether
    /// a signed copy made earlier still reflects what the user has asked for,
    /// or whether re-signing is the only honest answer. See
    /// `LibraryStore.reusableSignature`.
    var lastChanged: Date {
        [defaultsURL, overridesURL]
            .compactMap {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
            }
            .max() ?? .distantPast
    }

    func hasOverride(forBundleIdentifier bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return overrides[bundleIdentifier] != nil
    }

    // MARK: Writing

    func setDefaults(_ options: SigningOptions) {
        defaults = options
        write(options, to: defaultsURL)
    }

    func setOverride(_ options: SigningOptions, forBundleIdentifier bundleIdentifier: String) {
        overrides[bundleIdentifier] = options
        write(overrides, to: overridesURL)
    }

    func clearOverride(forBundleIdentifier bundleIdentifier: String) {
        overrides.removeValue(forKey: bundleIdentifier)
        write(overrides, to: overridesURL)
    }

    func clearAllOverrides() {
        overrides = [:]
        write(overrides, to: overridesURL)
    }

    // MARK: Presets

    @discardableResult
    func savePreset(name: String, options: SigningOptions) -> SigningPreset {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let preset = SigningPreset(name: trimmed.isEmpty ? "Untitled" : trimmed,
                                   options: options)
        presets.append(preset)
        presets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        write(presets, to: presetsURL)
        return preset
    }

    func updatePreset(_ preset: SigningPreset, options: SigningOptions) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[index].options = options
        write(presets, to: presetsURL)
    }

    func deletePreset(_ preset: SigningPreset) {
        presets.removeAll { $0.id == preset.id }
        write(presets, to: presetsURL)
    }

    // MARK: Tweak bookkeeping

    /// Drops a deleted tweak from every stored option set.
    ///
    /// Without this, deleting a tweak leaves dangling IDs that resolve to
    /// nothing at sign time - the sign would quietly succeed with the tweak
    /// missing, which is worse than failing.
    func forgetTweak(id: UUID) {
        if defaults.injectedTweakIDs.contains(id) {
            defaults.injectedTweakIDs.removeAll { $0 == id }
            write(defaults, to: defaultsURL)
        }

        var overridesChanged = false
        for (bundleID, var options) in overrides where options.injectedTweakIDs.contains(id) {
            options.injectedTweakIDs.removeAll { $0 == id }
            overrides[bundleID] = options
            overridesChanged = true
        }
        if overridesChanged { write(overrides, to: overridesURL) }

        var presetsChanged = false
        for index in presets.indices where presets[index].options.injectedTweakIDs.contains(id) {
            presets[index].options.injectedTweakIDs.removeAll { $0 == id }
            presetsChanged = true
        }
        if presetsChanged { write(presets, to: presetsURL) }
    }

    /// Points every stored option set at a tweak's newer build.
    func replaceTweak(old: UUID, with new: UUID) {
        func swap(_ ids: inout [UUID]) -> Bool {
            guard ids.contains(old) else { return false }
            var seen = Set<UUID>()
            ids = ids.map { $0 == old ? new : $0 }.filter { seen.insert($0).inserted }
            return true
        }

        if swap(&defaults.injectedTweakIDs) { write(defaults, to: defaultsURL) }

        var overridesChanged = false
        for (bundleID, var options) in overrides where swap(&options.injectedTweakIDs) {
            overrides[bundleID] = options
            overridesChanged = true
        }
        if overridesChanged { write(overrides, to: overridesURL) }

        var presetsChanged = false
        for index in presets.indices where swap(&presets[index].options.injectedTweakIDs) {
            presetsChanged = true
        }
        if presetsChanged { write(presets, to: presetsURL) }
    }

    // MARK: Private

    private func read<T: Decodable>(_ url: URL, as type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
