//
//  CertificateMarketTests.swift
//  CrucibleTests
//
//  The market is a joke, but it is a joke made of arithmetic that runs on a
//  five-minute timer nobody wants to sit through by hand.
//

import XCTest
@testable import Crucible

final class CertificateMarketTests: XCTestCase {

    // MARK: - Noise

    /// The bug this pins: raw FNV-1a over seeds differing only in a trailing
    /// digit produced a constant delta, so every listing's hour-on-hour move
    /// was the same number. The finaliser has to break that.
    func testConsecutiveSeedsAreNotCorrelated() {
        let deltas = (0..<64).map { index -> Double in
            MarketNoise.unit("SEED\(index)#1000") - MarketNoise.unit("SEED\(index)#999")
        }

        let distinct = Set(deltas.map { ($0 * 1000).rounded() })
        XCTAssertGreaterThan(distinct.count, 32,
                             "consecutive-seed deltas are collapsing onto a few values")
    }

    func testUnitIsInRangeAndStable() {
        for seed in ["a", "NRDHVN#1", "settle:" + UUID().uuidString] {
            let value = MarketNoise.unit(seed)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThan(value, 1)
            XCTAssertEqual(value, MarketNoise.unit(seed))
        }
    }

    func testQuoteStaysInsideTheClamp() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for listing in CertificateListing.all {
            for hour in 0..<200 {
                let risk = listing.risk(at: start.addingTimeInterval(Double(hour) * 3600))
                XCTAssertGreaterThanOrEqual(risk, 0.03)
                XCTAssertLessThanOrEqual(risk, 0.94)
            }
        }
    }

    // MARK: - Odds

    func testLongerHorizonsCarryMoreRisk() {
        let scalp = position(horizon: .scalp)
        let session = position(horizon: .session)
        let overnight = position(horizon: .overnight)

        XCTAssertLessThan(scalp.effectiveRevocationChance, session.effectiveRevocationChance)
        XCTAssertLessThan(session.effectiveRevocationChance, overnight.effectiveRevocationChance)
    }

    /// A five-minute bet on revocation used to price at ninety to one, which is
    /// not a bet, it is a lottery ticket.
    func testShortRevocationBetsStayPlayable() {
        let scalp = position(horizon: .scalp, side: .revoked, risk: 0.12)
        XCTAssertLessThan(scalp.payoutIfWon, 40 * scalp.stake)
        XCTAssertGreaterThan(scalp.payoutIfWon, scalp.stake)
    }

    func testAWinAlwaysReturnsMoreThanTheStake() {
        for side in MarketPosition.Side.allCases {
            for horizon in MarketPosition.Horizon.allCases {
                for risk in [0.03, 0.2, 0.5, 0.94] {
                    let bet = position(horizon: horizon, side: side, risk: risk)
                    XCTAssertGreaterThan(bet.payoutIfWon, bet.stake,
                                         "\(side) \(horizon) at \(risk)")
                }
            }
        }
    }

    // MARK: - Settlement

    func testSettlementIsFixedAtTheMomentTheBetIsPlaced() {
        let bet = position(horizon: .overnight)
        let outcomes = (0..<10).map { _ in bet.wouldBeRevoked }
        XCTAssertEqual(Set(outcomes).count, 1)
    }

    @MainActor func testSettlingPaysWinnersAndKeepsLosersStakes() {
        let defaults = isolatedDefaults()
        let store = CertificateMarketStore(defaults: defaults)
        let opened = Date(timeIntervalSince1970: 1_700_000_000)

        store.place(listing: CertificateListing.all[0], side: .revoked,
                    horizon: .scalp, stake: 250, now: opened)

        XCTAssertEqual(store.balance, CertificateMarketStore.openingBalance - 250)
        XCTAssertEqual(store.open.count, 1)

        // Not yet due: nothing moves.
        store.settleDue(now: opened.addingTimeInterval(60))
        XCTAssertEqual(store.open.count, 1)

        let bet = store.open[0]
        store.settleDue(now: opened.addingTimeInterval(bet.horizon.seconds + 1))

        XCTAssertTrue(store.open.isEmpty)
        XCTAssertEqual(store.closed.count, 1)

        let settled = store.closed[0]
        XCTAssertEqual(settled.won, (settled.side == .revoked) == settled.wouldBeRevoked)
        XCTAssertEqual(store.balance,
                       CertificateMarketStore.openingBalance - 250 + (settled.payout ?? 0))
    }

    @MainActor func testCannotStakeMoreThanTheBalance() {
        let store = CertificateMarketStore(defaults: isolatedDefaults())
        store.place(listing: CertificateListing.all[0], side: .survives,
                    horizon: .session, stake: 999_999)

        XCTAssertEqual(store.balance, 0)
        XCTAssertEqual(store.open.first?.stake, CertificateMarketStore.openingBalance)
    }

    @MainActor func testBailoutOnlyAppliesWhenThereIsNothingLeft() {
        let store = CertificateMarketStore(defaults: isolatedDefaults())

        store.bailout()
        XCTAssertEqual(store.balance, CertificateMarketStore.openingBalance,
                       "a bailout with credits in hand is not a bailout")

        store.place(listing: CertificateListing.all[0], side: .survives,
                    horizon: .overnight, stake: CertificateMarketStore.openingBalance)
        XCTAssertFalse(store.isBust, "a running position is not bust")

        store.bailout()
        XCTAssertEqual(store.balance, 0)
    }

    // MARK: - Helpers

    private func position(horizon: MarketPosition.Horizon,
                          side: MarketPosition.Side = .revoked,
                          risk: Double = 0.3) -> MarketPosition {
        MarketPosition(id: "test-\(side)-\(horizon)-\(risk)",
                       listingID: "NRDHVN",
                       side: side,
                       horizon: horizon,
                       stake: 100,
                       riskAtOpen: risk,
                       openedAt: Date(timeIntervalSince1970: 0),
                       closesAt: Date(timeIntervalSince1970: horizon.seconds))
    }

    private func isolatedDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: "market.tests.\(UUID().uuidString)")!
        return defaults
    }
}
