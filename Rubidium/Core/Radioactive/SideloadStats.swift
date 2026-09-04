//
//  SideloadStats.swift
//  Rubidium
//
//  The running record of what has been signed and installed on this device.
//
//  Achievements and leaderboards are both derived from this one record rather
//  than each counting for themselves - two tallies of the same events drift
//  apart the moment one of them gains a case the other does not.
//
//  Local only, and deliberately so. Nothing here is uploaded, and there is no
//  global leaderboard to place on: these are records against yourself.
//

import Combine
import Foundation

// MARK: - Record

struct SideloadStats: Codable, Equatable, Sendable {

    var signCount = 0
    var installCount = 0
    var importCount = 0
    var certificatesImported = 0
    var ritualsCompleted = 0

    var largestSignedBytes: Int64 = 0
    var largestInstalledBytes: Int64 = 0
    var totalSignedBytes: Int64 = 0

    /// Signs started between 02:00 and 05:00 local time.
    var lateNightSigns = 0

    var fastestSignSeconds: Double?
    var slowestSignSeconds: Double?

    /// One entry per calendar day a sign completed, as "yyyy-MM-dd", sorted.
    /// Days rather than timestamps: every streak question is a day question,
    /// and storing every timestamp forever would grow without bound.
    var signDays: [String] = []

    /// Highest number of signs completed within one calendar day.
    var mostSignsInOneDay = 0

    /// Signs completed today, kept so `mostSignsInOneDay` can be maintained
    /// without retaining per-sign timestamps.
    var signsToday = 0
    var signsTodayKey: String?

    // MARK: Derived

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Longest run of consecutive days with at least one sign.
    var longestSignStreak: Int {
        let days = signDays.compactMap { Self.dayFormatter.date(from: $0) }.sorted()
        guard !days.isEmpty else { return 0 }

        let calendar = Calendar(identifier: .gregorian)
        var best = 1
        var run = 1
        for (previous, day) in zip(days, days.dropFirst()) {
            if calendar.dateComponents([.day], from: previous, to: day).day == 1 {
                run += 1
                best = max(best, run)
            } else {
                run = 1
            }
        }
        return best
    }

    var distinctSignDays: Int { signDays.count }
}

// MARK: - Store

@MainActor
final class SideloadStatsStore: ObservableObject {

    /// One instance, reached from the pipeline as well as from views.
    ///
    /// Recording happens deep in stores that have no business gaining a
    /// dependency on a leaderboard, and threading one through every call site
    /// would couple the signing path to a joke feature. A single shared record
    /// is the smaller compromise.
    static let shared = SideloadStatsStore()

    @Published private(set) var stats: SideloadStats

    private static let key = "sideload.stats"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(SideloadStats.self, from: data) {
            stats = decoded
        } else {
            stats = SideloadStats()
        }
    }

    // MARK: Recording

    func recordSign(bytes: Int64, duration: TimeInterval, at date: Date = Date()) {
        var next = stats
        next.signCount += 1
        next.totalSignedBytes += max(0, bytes)
        next.largestSignedBytes = max(next.largestSignedBytes, bytes)

        next.fastestSignSeconds = next.fastestSignSeconds.map { min($0, duration) } ?? duration
        next.slowestSignSeconds = next.slowestSignSeconds.map { max($0, duration) } ?? duration

        let hour = Calendar.current.component(.hour, from: date)
        if hour >= 2 && hour < 5 { next.lateNightSigns += 1 }

        let key = SideloadStats.dayFormatter.string(from: date)
        if !next.signDays.contains(key) {
            next.signDays.append(key)
            next.signDays.sort()
        }

        if next.signsTodayKey == key {
            next.signsToday += 1
        } else {
            next.signsTodayKey = key
            next.signsToday = 1
        }
        next.mostSignsInOneDay = max(next.mostSignsInOneDay, next.signsToday)

        commit(next)
    }

    func recordInstall(bytes: Int64) {
        var next = stats
        next.installCount += 1
        next.largestInstalledBytes = max(next.largestInstalledBytes, bytes)
        commit(next)
    }

    func recordImport() {
        var next = stats
        next.importCount += 1
        commit(next)
    }

    func recordCertificateImport() {
        var next = stats
        next.certificatesImported += 1
        commit(next)
    }

    func recordRitual() {
        var next = stats
        next.ritualsCompleted += 1
        commit(next)
    }

    func reset() {
        commit(SideloadStats())
    }

    private func commit(_ next: SideloadStats) {
        stats = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
