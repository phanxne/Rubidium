//
//  GachaReveal.swift
//  Rubidium
//
//  The loot box that stands between a finished job and the user seeing it.
//
//  Everything here is cosmetic. The app is signed, registered and (for an
//  install) already handed to iOS before this appears, so closing it early
//  costs nothing - which is why "Skip" is on screen the whole time, even
//  during the part that is meant to feel like it cannot be skipped.
//

import SwiftUI
import UIKit

struct GachaReveal: View {

    let appName: String
    let onFinish: () -> Void

    @State private var rarity: GachaRarity?
    @State private var crateWobble: CGFloat = 0
    @State private var burst: CGFloat = 0
    @State private var glow: CGFloat = 0
    @State private var canContinue = false

    var body: some View {
        ZStack {
            backdrop

            if let rarity {
                opened(rarity)
            } else {
                crate
            }
        }
        .overlay(alignment: .topTrailing) {
            Button("Skip") { onFinish() }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 52)
                .padding(.trailing, 24)
        }
        .animation(.snappy, value: rarity)
    }

    // MARK: Backdrop

    private var backdrop: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            if let rarity, rarity == .rare || rarity == .legendary {
                // The light show: a slowly rotating cone of rays behind the
                // seal. Only the two rare tiers get it - a light show every
                // time is wallpaper, not a reward.
                RaysView(tint: rarity.tint)
                    .rotationEffect(.degrees(glow * 360))
                    .opacity(0.35)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Closed

    private var crate: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "shippingbox.fill")
                .font(.system(size: 96))
                .foregroundStyle(.yellow)
                .rotationEffect(.degrees(crateWobble))

            VStack(spacing: 6) {
                Text("Unpacking \(appName)")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("Tap the crate.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(32)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onAppear(perform: wobble)
    }

    private func wobble() {
        withAnimation(.easeInOut(duration: 0.35).repeatForever(autoreverses: true)) {
            crateWobble = 5
        }
    }

    private func open() {
        let drawn = GachaRarity.roll()
        rarity = drawn

        // The only reward that is actually different per tier, other than how
        // long you are made to wait.
        UINotificationFeedbackGenerator().notificationOccurred(
            drawn == .common ? .warning : .success)

        withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) { burst = 1 }
        withAnimation(.linear(duration: drawn.showDuration).repeatForever(autoreverses: false)) {
            glow = 1
        }

        // The show runs its length before the button appears. Skip is still
        // there the whole time; this only decides when the polite exit shows up.
        DispatchQueue.main.asyncAfter(deadline: .now() + drawn.showDuration) {
            withAnimation { canContinue = true }
        }
    }

    // MARK: Opened

    private func opened(_ rarity: GachaRarity) -> some View {
        VStack(spacing: 22) {
            Spacer()

            ZStack {
                Circle()
                    .fill(rarity.tint.opacity(0.18))
                    .frame(width: 190, height: 190)
                    .scaleEffect(0.8 + burst * 0.2)

                Image(systemName: "app.gift.fill")
                    .font(.system(size: 82))
                    .foregroundStyle(rarity.tint)
                    .scaleEffect(0.6 + burst * 0.4)
            }

            VStack(spacing: 10) {
                Text(rarity.title)
                    .font(.system(size: 15, weight: .semibold))
                    .textCase(.uppercase)
                    .kerning(1.6)
                    .foregroundStyle(rarity.tint)

                Text(appName)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)

                Text(rarity.line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: "\(rarity.weight) in 100")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            if canContinue {
                Button(action: onFinish) {
                    Text("Take the app")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(rarity.tint))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            } else {
                ProgressView()
                    .padding(.vertical, 16)
            }
        }
        .padding(32)
    }
}

/// A cone of rays, drawn once and rotated. Cheap enough to spin for fourteen
/// seconds without warming the phone up, which another feature on this screen
/// already handles.
private struct RaysView: View {

    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let radius = max(geo.size.width, geo.size.height)

            ZStack {
                ForEach(0..<16, id: \.self) { index in
                    Path { path in
                        path.move(to: .zero)
                        path.addLine(to: CGPoint(x: radius, y: -radius * 0.09))
                        path.addLine(to: CGPoint(x: radius, y: radius * 0.09))
                        path.closeSubpath()
                    }
                    .fill(tint)
                    .rotationEffect(.degrees(Double(index) * 22.5))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}
