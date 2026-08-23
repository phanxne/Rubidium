//
//  AchievementsScreen.swift
//  Crucible
//
//  Three visual tiers, following the same idea as Arcal's:
//    Green   - ordinary. Flat border, no animation.
//    Gold    - the hard ones. A tall gradient scrolls inside a stroked border,
//              so the highlight travels without ever splitting or gapping.
//    Diamond - Ascendant. The same travelling border in ice blue, plus a
//              gradient drifting across the card behind it.
//

import SwiftUI

struct AchievementsScreen: View {

    @EnvironmentObject private var statsStore: SideloadStatsStore
    @EnvironmentObject private var achievements: SideloadAchievementStore
    @EnvironmentObject private var radioactive: RadioactiveStore

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    private var items: [SideloadAchievement] {
        SideloadAchievementEngine.evaluate(stats: statsStore.stats,
                                           armedRadioactive: radioactive.activeCount)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                levelHeader

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items) { achievement in
                        // A Button, not a tap gesture on the badge: the card's
                        // own geometry comes from a Color.clear, whose hit
                        // testing is unreliable, and a button also gets the
                        // press feedback for free.
                        Button {
                            // Locked ones open too - the celebration screen
                            // renders a locked state, and previewing what you
                            // are working toward is the point of the grid.
                            achievements.celebrate(achievement)
                        } label: {
                            AchievementBadge(achievement: achievement)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Achievements")
        .navigationBarTitleDisplayMode(.inline)
        // The celebration is presented at the root, not here: it has to be
        // able to fire while the user is signing on another tab, and two
        // presenters for one published value fight each other.
    }

    private var levelHeader: some View {
        let level = SideloadAchievementEngine.level(for: items)
        return VStack(spacing: 10) {
            Text(level.title)
                .font(.system(size: 32, weight: .bold, design: .rounded))

            Text("\(level.unlocked) of \(level.total) unlocked")
                .font(.footnote)
                .foregroundStyle(.secondary)

            ProgressView(value: Double(level.unlocked), total: Double(max(level.total, 1)))
                .tint(.yellow)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground)))
    }
}

// MARK: - Badge

struct AchievementBadge: View {

    let achievement: SideloadAchievement

    /// Drives the border gradient's travel for gold and diamond.
    @State private var phase: CGFloat = 0
    /// Drives the background drift for diamond only.
    @State private var drift: CGFloat = 0

    private static let goldBorder = [Color(hex: "#C8860A"), Color(hex: "#FFE566"),
                                     Color(hex: "#FFA520"), Color(hex: "#C8860A")]
    private static let diamondBorder = [Color(hex: "#89CFF0"), Color(hex: "#E0FFFF"),
                                        Color(hex: "#89CFF0")]

    private var isGold: Bool { achievement.tier == .gold }
    private var isDiamond: Bool { achievement.tier == .diamond }
    private var locked: Bool { !achievement.isUnlocked }

    private var accent: Color {
        switch achievement.tier {
        case .green:   return .green
        case .gold:    return Color(hex: "#FFA520")
        case .diamond: return Color(hex: "#89CFF0")
        }
    }

    var body: some View {
        // Color.clear owns the geometry so every card is a perfect square from
        // the column width - a long title can no longer stretch one card taller
        // than the one beside it.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    // Contents scale with the card, so a badge is not cramped
                    // on a small phone and loose on a large one. Reference is
                    // this grid's own two-column width on a 390pt screen.
                    let s = geo.size.width / 175
                    ZStack {
                        background
                        content(scale: s)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            // Decorative only. The travelling gradient's geometry is taller
            // than the card, and even masked it would still take taps meant
            // for the badge underneath it.
            .overlay { border.allowsHitTesting(false) }
            .opacity(locked ? 0.55 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onAppear(perform: animate)
    }

    @ViewBuilder private var background: some View {
        let base = RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))

        if isDiamond && !locked {
            base.overlay {
                LinearGradient(colors: [Color(hex: "#89CFF0").opacity(0.35),
                                        .clear,
                                        Color(hex: "#E0FFFF").opacity(0.30)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                    .offset(x: drift * 40, y: drift * 40)
                    .blendMode(.plusLighter)
            }
        } else {
            base
        }
    }

    private func content(scale s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            ZStack {
                Circle()
                    .fill(locked ? Color.secondary.opacity(0.18) : accent.opacity(0.20))
                    .frame(width: 44 * s, height: 44 * s)

                Image(systemName: locked ? "lock.fill" : achievement.symbol)
                    .font(.system(size: 20 * s, weight: .semibold))
                    .foregroundStyle(locked ? Color.secondary : accent)
            }

            Spacer(minLength: 0)

            Text(achievement.title)
                .font(.system(size: 15 * s, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(achievement.detail)
                .font(.system(size: 11 * s))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if locked {
                ProgressView(value: achievement.fraction)
                    .tint(accent)
                // verbatim: SwiftUI localises an interpolated Int, which puts a
                // grouping separator in the goal ("0 / 1'000"). These are
                // counters, not quantities to be formatted for a reader.
                Text(verbatim: "\(achievement.shownProgress) / \(achievement.goal)")
                    .font(.system(size: 10 * s, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var border: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        if locked {
            shape.strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        } else if isGold || isDiamond {
            GeometryReader { geo in
                let colors = isDiamond ? Self.diamondBorder : Self.goldBorder
                // Three times the card height so the gradient can travel a full
                // card length without either end ever entering the frame.
                LinearGradient(colors: colors + colors.reversed(),
                               startPoint: .top, endPoint: .bottom)
                    .frame(width: geo.size.width, height: geo.size.height * 3)
                    .offset(y: -geo.size.height + phase * geo.size.height)
            }
            .mask(shape.strokeBorder(lineWidth: 2))
        } else {
            shape.strokeBorder(Color.green.opacity(0.8), lineWidth: 1.5)
        }
    }

    private func animate() {
        guard !locked, isGold || isDiamond else { return }
        withAnimation(.linear(duration: 3).repeatForever(autoreverses: true)) {
            phase = 1
        }
        if isDiamond {
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) {
                drift = 1
            }
        }
    }
}
