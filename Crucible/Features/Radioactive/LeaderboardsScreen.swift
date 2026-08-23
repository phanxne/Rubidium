//
//  LeaderboardsScreen.swift
//  Crucible
//
//  Local records. There is no global board and nothing is uploaded - these are
//  records against yourself, which is the only honest kind for an app that runs
//  entirely on one device.
//

import SwiftUI

struct LeaderboardsScreen: View {

    @EnvironmentObject private var statsStore: SideloadStatsStore
    @State private var confirmingReset = false

    private var stats: SideloadStats { statsStore.stats }

    var body: some View {
        List {
            Section {
                record("Heaviest install", bytes: stats.largestInstalledBytes,
                       symbol: "scalemass.fill")
                record("Heaviest sign", bytes: stats.largestSignedBytes,
                       symbol: "shippingbox.fill")
                record("Total signed", bytes: stats.totalSignedBytes,
                       symbol: "sum")
            } header: {
                Text("Weight")
            }

            Section {
                record("Apps signed", value: stats.signCount, symbol: "hammer.fill")
                record("Apps installed", value: stats.installCount,
                       symbol: "arrow.down.circle.fill")
                record("IPAs imported", value: stats.importCount, symbol: "tray.full.fill")
                record("Rituals completed", value: stats.ritualsCompleted,
                       symbol: "hands.clap.fill")
            } header: {
                Text("Volume")
            }

            Section {
                record("Most in one day", value: stats.mostSignsInOneDay, symbol: "bolt.fill")
                record("Longest streak", value: stats.longestSignStreak,
                       symbol: "chart.line.uptrend.xyaxis", suffix: "days")
                record("Days signed", value: stats.distinctSignDays, symbol: "calendar")
                record("Signed 2am–5am", value: stats.lateNightSigns,
                       symbol: "moon.stars.fill")
            } header: {
                Text("Habits")
            } footer: {
                Text("Nothing here leaves the device. There is no global leaderboard.")
            }

            if stats.fastestSignSeconds != nil {
                Section {
                    record("Fastest sign", seconds: stats.fastestSignSeconds,
                           symbol: "hare.fill")
                    record("Slowest sign", seconds: stats.slowestSignSeconds,
                           symbol: "tortoise.fill")
                } header: {
                    Text("Speed")
                }
            }

            Section {
                Button(role: .destructive) { confirmingReset = true } label: {
                    Label("Reset all records", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("Leaderboards")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset all records?",
                            isPresented: $confirmingReset,
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) { statsStore.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears every record. Achievements already unlocked stay unlocked.")
        }
    }

    // MARK: Rows

    private func record(_ label: String, value: Int,
                        symbol: String, suffix: String? = nil) -> some View {
        row(label, symbol: symbol,
            value: value == 0 ? "—" : "\(value)\(suffix.map { " \($0)" } ?? "")")
    }

    private func record(_ label: String, bytes: Int64, symbol: String) -> some View {
        row(label, symbol: symbol,
            value: bytes == 0 ? "—"
                 : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
    }

    private func record(_ label: String, seconds: Double?, symbol: String) -> some View {
        row(label, symbol: symbol,
            value: seconds.map { String(format: "%.1fs", $0) } ?? "—")
    }

    private func row(_ label: String, symbol: String, value: String) -> some View {
        HStack {
            Label(label, systemImage: symbol)
            Spacer()
            Text(verbatim: value)
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(value == "—" ? .secondary : .primary)
        }
    }
}
