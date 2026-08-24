//
//  CertificateMarket.swift
//  Crucible
//
//  A fake prediction market on certificate revocation.
//
//  Nothing here touches money, and none of the certificates are real: the
//  listings are invented companies with invented team IDs. Betting on whether
//  a *real* enterprise certificate gets pulled would be a market on somebody
//  else's livelihood, which is a different joke than the one being told.
//
//  Prices are a pure function of (listing, time) rather than a stored series.
//  A market that only moves while the app is open is not a market, and keeping
//  a real tick history would mean a background task for a gag - so the quoted
//  risk is value noise seeded on the listing's id and the hour, interpolated
//  smoothly. It drifts while the app is closed, it is identical on every
//  device at the same instant, and it costs nothing to compute.
//

import Foundation
import SwiftUI

// MARK: - Determinism

/// Seeded values for the market. Not cryptographic and not meant to be - it
/// only has to be stable, cheap and evenly spread.
enum MarketNoise {

    /// FNV-1a, then a splitmix64 finaliser.
    ///
    /// The finaliser is not optional. Raw FNV-1a over seeds that differ only
    /// in a trailing digit ("NRDHVN#493021" and "#493022") comes out a fixed
    /// distance apart, so every listing's hour-on-hour change was the same
    /// number with a different sign. Avalanching the output breaks that.
    static func hash(_ string: String) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01B3
        }

        value ^= value >> 30
        value = value &* 0xbf58_476d_1ce4_e5b9
        value ^= value >> 27
        value = value &* 0x94d0_49bb_1331_11eb
        value ^= value >> 31
        return value
    }

    /// A stable value in 0..<1 for a string.
    static func unit(_ string: String) -> Double {
        Double(hash(string) >> 11) * (1.0 / 9_007_199_254_740_992.0)   // 2^53
    }

    /// Smoothly interpolated noise over hours, so the quote wanders instead of
    /// jumping on the hour.
    static func drift(seed: String, at date: Date) -> Double {
        let hours = date.timeIntervalSince1970 / 3600
        let step = floor(hours)
        let fraction = hours - step

        let a = unit("\(seed)#\(Int(step))")
        let b = unit("\(seed)#\(Int(step) + 1)")
        let eased = fraction * fraction * (3 - 2 * fraction)   // smoothstep
        return a + (b - a) * eased
    }
}

// MARK: - Listings

/// An invented certificate, quoted as a daily probability of revocation.
struct CertificateListing: Identifiable, Hashable, Sendable {

    let id: String
    let name: String
    let teamID: String
    /// Probability the certificate is revoked within a day, before drift.
    let baseRisk: Double

    /// The quote right now: base risk plus drift, clamped away from the ends
    /// so the odds never divide by something near zero.
    func risk(at date: Date) -> Double {
        let wobble = MarketNoise.drift(seed: id, at: date) - 0.5
        return min(0.94, max(0.03, baseRisk + wobble * 0.22))
    }

    /// Where the quote was an hour ago, for the up/down arrow.
    func change(at date: Date) -> Double {
        risk(at: date) - risk(at: date.addingTimeInterval(-3600))
    }

    static let all: [CertificateListing] = [
        .init(id: "NRDHVN", name: "Nordhaven Logistics AB",
              teamID: "K9J4XQ2M7T", baseRisk: 0.18),
        .init(id: "PALEGR", name: "Pale Green Diagnostics",
              teamID: "7Y2WD6RB4N", baseRisk: 0.31),
        .init(id: "MERIDN", name: "Meridian Facilities Group",
              teamID: "QQ83LMV5PZ", baseRisk: 0.09),
        .init(id: "HOLLOW", name: "Hollowbrook Dental Partners",
              teamID: "V4T7NC9XKD", baseRisk: 0.44),
        .init(id: "ASTRLB", name: "Astrolabe Freight Systems",
              teamID: "M2H6GJ8WRF", baseRisk: 0.12),
        .init(id: "CNDLWK", name: "Candlewick Property Trust",
              teamID: "B5PX3ZT9QC", baseRisk: 0.57),
        .init(id: "TINCUP", name: "Tin Cup Beverage Co.",
              teamID: "D8RK4YN2WH", baseRisk: 0.26),
        .init(id: "GRTLKS", name: "Great Lakes Orthotics",
              teamID: "F3MW7QB6LV", baseRisk: 0.38),
    ]

    static func listing(id: String) -> CertificateListing? {
        all.first { $0.id == id }
    }
}

// MARK: - Positions

struct MarketPosition: Codable, Identifiable, Hashable {

    enum Side: String, Codable, CaseIterable, Identifiable {
        case survives, revoked
        var id: String { rawValue }

        var title: String { self == .survives ? "Survives" : "Gets revoked" }
        var symbolName: String {
            self == .survives ? "shield.lefthalf.filled" : "xmark.seal.fill"
        }
    }

    enum Horizon: String, Codable, CaseIterable, Identifiable {
        case scalp, session, overnight
        var id: String { rawValue }

        var title: String {
            switch self {
            case .scalp:     return "5 minutes"
            case .session:   return "1 hour"
            case .overnight: return "24 hours"
            }
        }

        var seconds: TimeInterval {
            switch self {
            case .scalp:     return 5 * 60
            case .session:   return 3600
            case .overnight: return 24 * 3600
            }
        }

        /// How much of the quoted daily risk is in play over this horizon.
        ///
        /// Deliberately not the honest compounding maths. A 12%-per-day
        /// certificate has a 0.04% chance of being pulled in any given five
        /// minutes, which prices the short bet at ninety to one and makes it
        /// unwinnable in practice. These weights keep every horizon playable
        /// and still make the long one the riskier bet.
        var riskWeight: Double {
            switch self {
            case .scalp:     return 0.35
            case .session:   return 0.6
            case .overnight: return 1.0
            }
        }
    }

    let id: String
    let listingID: String
    let side: Side
    let horizon: Horizon
    let stake: Int
    /// The quote when the position was opened. Odds are fixed at that moment,
    /// so later drift cannot retroactively change what a settled bet paid.
    let riskAtOpen: Double
    let openedAt: Date
    let closesAt: Date

    var settled: Bool = false
    var won: Bool?
    var payout: Int?

    /// The probability the position is actually settled against, scaled from
    /// the quoted per-day risk to the horizon that was chosen.
    var effectiveRevocationChance: Double {
        min(0.97, riskAtOpen * horizon.riskWeight)
    }

    /// What the stake returns on a win, stake included.
    ///
    /// The house keeps a tenth. It is a fake market run by a sideloader; of
    /// course it takes a cut.
    var payoutIfWon: Int {
        let chance = effectiveRevocationChance
        let winning = side == .revoked ? chance : 1 - chance
        return max(stake + 1, Int((Double(stake) * 0.9 / max(winning, 0.01)).rounded()))
    }

    /// Settlement is a fixed draw against the position's own id, so the result
    /// is decided the moment the bet is placed and cannot be re-rolled by
    /// closing and reopening the screen.
    var wouldBeRevoked: Bool {
        MarketNoise.unit("settle:" + id) < effectiveRevocationChance
    }
}

// MARK: - Store

@MainActor
final class CertificateMarketStore: ObservableObject {

    static let openingBalance = 1_000

    @Published private(set) var balance: Int
    @Published private(set) var positions: [MarketPosition]

    private static let balanceKey = "market.balance"
    private static let positionsKey = "market.positions"
    private static let openedKey = "market.opened"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if defaults.bool(forKey: Self.openedKey) {
            balance = defaults.integer(forKey: Self.balanceKey)
        } else {
            balance = Self.openingBalance
            defaults.set(true, forKey: Self.openedKey)
            defaults.set(Self.openingBalance, forKey: Self.balanceKey)
        }

        if let data = defaults.data(forKey: Self.positionsKey),
           let decoded = try? JSONDecoder().decode([MarketPosition].self, from: data) {
            positions = decoded
        } else {
            positions = []
        }
    }

    var open: [MarketPosition] { positions.filter { !$0.settled }.sorted { $0.closesAt < $1.closesAt } }
    var closed: [MarketPosition] { positions.filter(\.settled).sorted { $0.closesAt > $1.closesAt } }

    /// Nothing left and nothing running. The only way out is a handout.
    var isBust: Bool { balance <= 0 && open.isEmpty }

    func place(listing: CertificateListing,
               side: MarketPosition.Side,
               horizon: MarketPosition.Horizon,
               stake: Int,
               now: Date = Date()) {
        let stake = min(stake, balance)
        guard stake > 0 else { return }

        let position = MarketPosition(
            id: UUID().uuidString,
            listingID: listing.id,
            side: side,
            horizon: horizon,
            stake: stake,
            riskAtOpen: listing.risk(at: now),
            openedAt: now,
            closesAt: now.addingTimeInterval(horizon.seconds))

        balance -= stake
        positions.append(position)
        persist()
    }

    /// Settles everything past its close. Called on appear and on a tick, so a
    /// position that matured while the app was closed settles on the way in.
    func settleDue(now: Date = Date()) {
        var changed = false

        for index in positions.indices where !positions[index].settled
                                          && positions[index].closesAt <= now {
            let position = positions[index]
            let revoked = position.wouldBeRevoked
            let won = (position.side == .revoked) == revoked
            let payout = won ? position.payoutIfWon : 0

            positions[index].settled = true
            positions[index].won = won
            positions[index].payout = payout
            balance += payout
            changed = true
        }

        if changed { persist() }
    }

    /// A hundred credits, once you have nothing. Deliberately not enough.
    func bailout() {
        guard isBust else { return }
        balance = 100
        persist()
    }

    func reset() {
        balance = Self.openingBalance
        positions = []
        persist()
    }

    private func persist() {
        defaults.set(balance, forKey: Self.balanceKey)
        if let data = try? JSONEncoder().encode(positions) {
            defaults.set(data, forKey: Self.positionsKey)
        }
    }
}
