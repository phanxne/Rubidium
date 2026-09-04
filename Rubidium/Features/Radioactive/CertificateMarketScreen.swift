//
//  CertificateMarketScreen.swift
//  Rubidium
//

import SwiftUI

struct CertificateMarketScreen: View {

    @EnvironmentObject private var market: CertificateMarketStore

    /// Drives the quotes and the countdowns. One second is enough for a
    /// market whose fastest position runs for five minutes.
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @State private var now = Date()
    @State private var trading: CertificateListing?
    @State private var confirmingReset = false

    var body: some View {
        List {
            balanceSection

            if !market.open.isEmpty {
                Section("Open") {
                    ForEach(market.open) { position in
                        OpenPositionRow(position: position, now: now)
                    }
                }
            }

            Section {
                ForEach(CertificateListing.all) { listing in
                    Button {
                        trading = listing
                    } label: {
                        ListingRow(listing: listing, now: now)
                    }
                    .buttonStyle(.plain)
                    .disabled(market.balance <= 0)
                }
            } header: {
                Text("Certificates")
            } footer: {
                Text("Every company on this list is invented, and so is every team ID. "
                   + "The quote is the chance the certificate is revoked within a day.")
            }

            if !market.closed.isEmpty {
                Section("Settled") {
                    ForEach(market.closed.prefix(20)) { position in
                        SettledPositionRow(position: position)
                    }
                }
            }

            Section {
                Button(role: .destructive) { confirmingReset = true } label: {
                    Text("Reset the market")
                }
            } footer: {
                Text("No real money and no real certificates change hands. Credits exist "
                   + "only on this device and buy nothing.")
            }
        }
        .navigationTitle("Risk Market")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(tick) { date in
            now = date
            market.settleDue(now: date)
        }
        .onAppear { market.settleDue() }
        .sheet(item: $trading) { listing in
            PlacePositionSheet(listing: listing)
        }
        .confirmationDialog("Reset the market?",
                            isPresented: $confirmingReset,
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) { market.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears every position and puts the balance back to "
               + "\(CertificateMarketStore.openingBalance) credits.")
        }
    }

    private var balanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "\(market.balance) CR")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())

                Text(market.isBust
                     ? "Out of credits, and nothing running."
                     : "Credits. They are not worth anything.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

            if market.isBust {
                Button {
                    withAnimation { market.bailout() }
                } label: {
                    Label("Take a 100 CR bailout", systemImage: "hand.raised.fill")
                }
            }
        }
    }
}

// MARK: - Rows

private struct ListingRow: View {

    let listing: CertificateListing
    let now: Date

    var body: some View {
        let risk = listing.risk(at: now)
        let change = listing.change(at: now)

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(listing.name)
                    .font(.subheadline.weight(.medium))
                Text(listing.teamID)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(risk.formatted(.percent.precision(.fractionLength(1))))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(colour(for: risk))

                HStack(spacing: 2) {
                    Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                    Text(abs(change).formatted(.percent.precision(.fractionLength(1))))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(change >= 0 ? .red : .green)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// High revocation risk reads as danger, because it is.
    private func colour(for risk: Double) -> Color {
        switch risk {
        case ..<0.2:  return .green
        case ..<0.45: return .yellow
        default:      return .red
        }
    }
}

private struct OpenPositionRow: View {

    let position: MarketPosition
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(position.side.title, systemImage: position.side.symbolName)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(remaining)
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(CertificateListing.listing(id: position.listingID)?.name ?? position.listingID)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(verbatim: "\(position.stake) CR → \(position.payoutIfWon) CR if it lands")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private var remaining: String {
        let seconds = max(0, Int(position.closesAt.timeIntervalSince(now)))
        if seconds >= 3600 {
            return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct SettledPositionRow: View {

    let position: MarketPosition

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(CertificateListing.listing(id: position.listingID)?.name
                     ?? position.listingID)
                    .font(.subheadline)
                Text("\(position.side.title) · \(position.horizon.title)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(verbatim: position.won == true
                 ? "+\((position.payout ?? 0) - position.stake) CR"
                 : "-\(position.stake) CR")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(position.won == true ? .green : .red)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Placing

private struct PlacePositionSheet: View {

    let listing: CertificateListing

    @EnvironmentObject private var market: CertificateMarketStore
    @Environment(\.dismiss) private var dismiss

    @State private var side: MarketPosition.Side = .revoked
    @State private var horizon: MarketPosition.Horizon = .scalp
    @State private var stake: Double = 100

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(listing.name)
                            .font(.headline)
                        Text(listing.teamID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(listing.risk(at: Date())
                            .formatted(.percent.precision(.fractionLength(1)))
                             + " chance of revocation per day")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("Position") {
                    Picker("Side", selection: $side) {
                        ForEach(MarketPosition.Side.allCases) { side in
                            Text(side.title).tag(side)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Settles in", selection: $horizon) {
                        ForEach(MarketPosition.Horizon.allCases) { horizon in
                            Text(horizon.title).tag(horizon)
                        }
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: "\(Int(stake)) CR")
                            .font(.title3.weight(.semibold).monospacedDigit())
                        Slider(value: $stake, in: 10...Double(max(market.balance, 10)), step: 10)
                    }
                } header: {
                    Text("Stake")
                } footer: {
                    Text(verbatim: "Returns \(preview.payoutIfWon) CR if it lands, "
                       + "nothing if it does not.")
                }
            }
            .navigationTitle("Take a position")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Place") {
                        market.place(listing: listing, side: side,
                                     horizon: horizon, stake: Int(stake))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(Int(stake) > market.balance)
                }
            }
            .onAppear { stake = Double(min(100, max(market.balance, 10))) }
        }
    }

    /// A throwaway position, only so the odds shown are computed by exactly the
    /// same code that will settle the real one.
    private var preview: MarketPosition {
        MarketPosition(id: "preview",
                       listingID: listing.id,
                       side: side,
                       horizon: horizon,
                       stake: Int(stake),
                       riskAtOpen: listing.risk(at: Date()),
                       openedAt: Date(),
                       closesAt: Date())
    }
}
