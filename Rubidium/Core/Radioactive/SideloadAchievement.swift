//
//  SideloadAchievement.swift
//  Rubidium
//
//  Achievements for signing apps, and the store that decides when one is new.
//
//  The engine is pure: it turns the stats record into a list, and has no notion
//  of an unlock "moment". The store supplies that by diffing each evaluation
//  against a persisted set of already-seen IDs, so a celebration fires exactly
//  once, exactly when something crosses into unlocked.
//
//  That split matters because the first evaluation on a device that already has
//  a hundred signs behind it would otherwise fire a hundred celebrations. The
//  first run is a silent backfill instead - see `bootstrap`.
//

import Combine
import Foundation

// MARK: - Model

struct SideloadAchievement: Identifiable, Hashable, Sendable {

    enum Tier: Hashable, Sendable { case green, gold, diamond }

    let id: String
    let title: String
    let detail: String
    let symbol: String
    let goal: Int
    let progress: Int
    var tier: Tier = .green

    var isUnlocked: Bool { progress >= goal }
    var fraction: Double { goal <= 0 ? 1 : min(1, Double(progress) / Double(goal)) }
    var shownProgress: Int { min(progress, goal) }
}

struct SideloadLevel: Hashable, Sendable {
    let title: String
    let index: Int
    let unlocked: Int
    let total: Int
}

// MARK: - Engine

enum SideloadAchievementEngine {

    /// Derives the full list from the stats record.
    ///
    /// `armedRadioactive` comes from the radioactive store rather than the
    /// stats record because it is a current setting, not an accumulated event -
    /// turning a switch off should take the "five at once" achievement's
    /// progress back down with it.
    static func evaluate(stats: SideloadStats,
                         armedRadioactive: Int = 0) -> [SideloadAchievement] {

        let megabyte: Int64 = 1_000_000

        let regular: [SideloadAchievement] = [
            // Green - the ordinary road.
            .init(id: "first_sign", title: "First Forge",
                  detail: "Sign your first app", symbol: "hammer.fill",
                  goal: 1, progress: stats.signCount),
            .init(id: "first_install", title: "It Lives",
                  detail: "Install something you signed", symbol: "arrow.down.circle.fill",
                  goal: 1, progress: stats.installCount),
            .init(id: "imports_10", title: "Hoarder",
                  detail: "Import 10 IPAs", symbol: "tray.full.fill",
                  goal: 10, progress: stats.importCount),
            .init(id: "signs_25", title: "Two Dozen and One",
                  detail: "Sign 25 apps", symbol: "square.stack.3d.up.fill",
                  goal: 25, progress: stats.signCount),
            .init(id: "certs_2", title: "Contingency",
                  detail: "Import a second certificate", symbol: "checkmark.seal.fill",
                  goal: 2, progress: stats.certificatesImported),
            .init(id: "days_7", title: "Habit",
                  detail: "Sign on 7 different days", symbol: "calendar",
                  goal: 7, progress: stats.distinctSignDays),

            // Gold - the ones that take a real decision.
            .init(id: "signs_100", title: "Industrial",
                  detail: "Sign 100 apps", symbol: "flame.fill",
                  goal: 100, progress: stats.signCount, tier: .gold),
            .init(id: "night_owl", title: "Night Shift",
                  detail: "Sign 10 apps between 2am and 5am", symbol: "moon.stars.fill",
                  goal: 10, progress: stats.lateNightSigns, tier: .gold),
            .init(id: "heavyweight", title: "Heavyweight",
                  detail: "Install an IPA over 1 GB", symbol: "scalemass.fill",
                  goal: 1000,
                  progress: Int(stats.largestInstalledBytes / megabyte), tier: .gold),
            .init(id: "streak_14", title: "Unbroken",
                  detail: "Sign on 14 consecutive days", symbol: "chart.line.uptrend.xyaxis",
                  goal: 14, progress: stats.longestSignStreak, tier: .gold),
            .init(id: "marathon", title: "Marathon",
                  detail: "Sign 10 apps in one day", symbol: "bolt.fill",
                  goal: 10, progress: stats.mostSignsInOneDay, tier: .gold),
            .init(id: "irradiated", title: "Irradiated",
                  detail: "Arm five radioactive features at once",
                  symbol: "exclamationmark.triangle.fill",
                  goal: 5, progress: armedRadioactive, tier: .gold),
            .init(id: "penitent", title: "Penitent",
                  detail: "Complete 25 rituals", symbol: "hands.clap.fill",
                  goal: 25, progress: stats.ritualsCompleted, tier: .gold)
        ]

        // Final boss - everything else, done.
        let ascendant = SideloadAchievement(
            id: "ascendant", title: "Ascendant",
            detail: "Unlock every achievement",
            symbol: "sparkles",
            goal: regular.count,
            progress: regular.filter(\.isUnlocked).count,
            tier: .diamond)

        // Diamond first, then gold, then green - hardest at the top.
        return [ascendant]
            + regular.filter { $0.tier == .gold }
            + regular.filter { $0.tier == .green }
    }

    static func level(for achievements: [SideloadAchievement]) -> SideloadLevel {
        let unlocked = achievements.filter(\.isUnlocked).count
        let total = achievements.count
        let titles = ["Curious", "Tinkerer", "Sideloader", "Forger",
                      "Smith", "Reprobate", "Ascendant"]
        let index = min(titles.count - 1,
                        Int((Double(unlocked) / Double(max(total, 1)))
                            * Double(titles.count - 1) + 0.0001))
        return SideloadLevel(title: titles[index], index: index,
                             unlocked: unlocked, total: total)
    }
}

// MARK: - Store

@MainActor
final class SideloadAchievementStore: ObservableObject {

    /// Set when an evaluation finds something that was not in the seen set.
    /// Never on the first ever evaluation - that is a silent backfill.
    @Published var newlyUnlocked: SideloadAchievement?

    private static let seenKey = "sideload.achievement.seen"
    private static let bootstrappedKey = "sideload.achievement.bootstrapped"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var seenIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.seenKey) ?? []) }
        set { defaults.set(Array(newValue), forKey: Self.seenKey) }
    }

    /// Persisted rather than a launch flag: an in-memory flag would reset every
    /// cold launch and re-backfill, and anything unlocked since would then read
    /// as new all over again.
    private var bootstrapped: Bool {
        get { defaults.bool(forKey: Self.bootstrappedKey) }
        set { defaults.set(newValue, forKey: Self.bootstrappedKey) }
    }

    /// Call after anything that could move progress.
    ///
    /// Fires for one achievement at a time. Others that crossed in the same
    /// batch stay unseen and are picked up on the next call - one celebration
    /// later, never skipped.
    func evaluate(_ achievements: [SideloadAchievement]) {
        guard bootstrapped else {
            bootstrapped = true
            seenIDs = seenIDs.union(achievements.filter(\.isUnlocked).map(\.id))
            return
        }

        var seen = seenIDs
        for achievement in achievements where achievement.isUnlocked
                                           && !seen.contains(achievement.id) {
            seen.insert(achievement.id)
            seenIDs = seen
            newlyUnlocked = achievement
            return
        }
    }

    /// Replay, for tapping a badge in the grid. Never touches the seen set, so
    /// it cannot affect what `evaluate` treats as new.
    func celebrate(_ achievement: SideloadAchievement) {
        newlyUnlocked = achievement
    }

    func clearCelebration() { newlyUnlocked = nil }

    func reset() {
        defaults.removeObject(forKey: Self.seenKey)
        defaults.removeObject(forKey: Self.bootstrappedKey)
        newlyUnlocked = nil
    }
}
