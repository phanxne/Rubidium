//
//  AchievementCelebration.swift
//  Crucible
//
//  The moment an achievement lands.
//
//  Presented for locked badges too, from a tap in the grid, so the screen has
//  to read correctly in both states rather than assuming a win.
//

import SwiftUI

struct AchievementCelebration: View {

    let achievement: SideloadAchievement
    let onDismiss: () -> Void

    @State private var sealScale: CGFloat = 0.4
    @State private var sealOpacity: Double = 0
    @State private var raysAngle: Double = 0
    @State private var textOffset: CGFloat = 24

    private var locked: Bool { !achievement.isUnlocked }

    private var accent: Color {
        switch achievement.tier {
        case .green:   return .green
        case .gold:    return Color(hex: "#FFA520")
        case .diamond: return Color(hex: "#89CFF0")
        }
    }

    var body: some View {
        ZStack {
            backdrop

            VStack(spacing: 28) {
                Spacer()

                seal

                VStack(spacing: 10) {
                    Text(locked ? "Locked" : "Unlocked")
                        .font(.footnote.weight(.semibold))
                        .textCase(.uppercase)
                        .kerning(1.4)
                        .foregroundStyle(accent)

                    Text(achievement.title)
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)

                    Text(achievement.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if locked {
                        Text("\(achievement.shownProgress) of \(achievement.goal)")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
                .offset(y: textOffset)
                .opacity(sealOpacity)
                .padding(.horizontal, 32)

                Spacer()

                Button(action: onDismiss) {
                    Text(locked ? "Close" : "Nice")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(accent)
                .padding(.horizontal, 32)
                .padding(.bottom, 40)
            }
        }
        .onAppear(perform: animate)
    }

    @ViewBuilder private var backdrop: some View {
        Color(.systemBackground).ignoresSafeArea()

        if !locked {
            // Rays only for a genuine unlock. Celebrating a locked badge with
            // the full light show would make the two states indistinguishable
            // at a glance, which is the one thing this screen must not do.
            RadialGradient(colors: [accent.opacity(0.28), .clear],
                           center: .center, startRadius: 0, endRadius: 320)
                .ignoresSafeArea()

            ForEach(0..<12, id: \.self) { index in
                Capsule()
                    .fill(accent.opacity(0.14))
                    .frame(width: 3, height: 160)
                    .offset(y: -180)
                    .rotationEffect(.degrees(Double(index) / 12 * 360 + raysAngle))
            }
            .ignoresSafeArea()
        }
    }

    private var seal: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(locked ? 0.12 : 0.22))
                .frame(width: 140, height: 140)

            Circle()
                .strokeBorder(accent.opacity(locked ? 0.3 : 0.9), lineWidth: 3)
                .frame(width: 140, height: 140)

            Image(systemName: locked ? "lock.fill" : achievement.symbol)
                .font(.system(size: 58, weight: .semibold))
                .foregroundStyle(locked ? Color.secondary : accent)
        }
        .scaleEffect(sealScale)
        .opacity(sealOpacity)
    }

    private func animate() {
        withAnimation(.spring(response: 0.55, dampingFraction: 0.6)) {
            sealScale = 1
            sealOpacity = 1
            textOffset = 0
        }
        guard !locked else { return }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.linear(duration: 24).repeatForever(autoreverses: false)) {
            raysAngle = 360
        }
    }
}
