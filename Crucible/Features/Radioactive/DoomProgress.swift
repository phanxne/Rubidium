//
//  DoomProgress.swift
//  Crucible
//
//  The progress bar you have to earn.
//
//  What this does NOT do is drive zsign. Signing is a blocking C call inside
//  a vendored library; nothing on screen can speed it up or slow it down, and
//  a bar that claimed otherwise would be lying about the one number the user
//  is actually watching.
//
//  What it does instead is gate the *reported* progress on the game: the bar
//  shows the lesser of how far the job has really got and how far you have
//  shot your way. Stop shooting and the bar stops, exactly as advertised;
//  the work carries on underneath, and the job is not finished until both
//  halves are. Abandoning closes the game and hands back the ordinary sheet,
//  because anything that can block a sign has to have a way out.
//

import SwiftUI
import UIKit

// MARK: - Game

/// A small top-down shooter. Positions are normalised 0-1 on both axes so the
/// simulation is resolution independent and the Canvas only scales at draw.
@MainActor
final class ShooterGame: ObservableObject {

    struct Entity: Identifiable {
        let id = UUID()
        var x: Double
        var y: Double
        var vx: Double = 0
    }

    static let killsToClear = 25

    /// Bumped every frame purely to drive redraws. The entities themselves are
    /// plain properties: publishing three arrays sixty times a second would
    /// diff them sixty times a second for nothing.
    @Published private(set) var frame = 0
    @Published private(set) var kills = 0
    /// Enemies that made it past you. Shown, because a score you cannot lose
    /// is not a score.
    @Published private(set) var leaks = 0

    private(set) var player = Entity(x: 0.5, y: 0.9)
    private(set) var bullets: [Entity] = []
    private(set) var enemies: [Entity] = []

    private var timer: Timer?
    private var lastFire: TimeInterval = 0
    private var lastSpawn: TimeInterval = 0
    private var clock: TimeInterval = 0

    var fraction: Double {
        min(1, Double(kills) / Double(Self.killsToClear))
    }

    var isClear: Bool { kills >= Self.killsToClear }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step(1.0 / 60) }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func aim(at x: Double) {
        player.x = min(0.95, max(0.05, x))
    }

    private func step(_ dt: TimeInterval) {
        clock += dt

        // Automatic fire. Aiming is the whole game; a fire button on a phone
        // is a second thumb nobody has.
        if clock - lastFire > 0.14 {
            lastFire = clock
            bullets.append(Entity(x: player.x, y: player.y - 0.03))
        }

        // Spawning tightens as you clear, so the last few kills are the ones
        // that cost you.
        let interval = max(0.45, 1.0 - Double(kills) * 0.02)
        if clock - lastSpawn > interval {
            lastSpawn = clock
            enemies.append(Entity(x: Double.random(in: 0.08...0.92),
                                  y: -0.05,
                                  vx: Double.random(in: -0.06...0.06)))
        }

        for index in bullets.indices { bullets[index].y -= 1.15 * dt }
        bullets.removeAll { $0.y < -0.05 }

        for index in enemies.indices {
            enemies[index].y += 0.10 * dt
            enemies[index].x += enemies[index].vx * dt
            if enemies[index].x < 0.05 || enemies[index].x > 0.95 {
                enemies[index].vx *= -1
            }
        }

        resolveHits()

        let escaped = enemies.filter { $0.y > 0.98 }
        if !escaped.isEmpty {
            enemies.removeAll { $0.y > 0.98 }
            leaks += escaped.count
            // Losing ground is the point: stopping is not the only way to
            // make the bar go backwards.
            kills = max(0, kills - escaped.count)
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }

        frame &+= 1
    }

    private func resolveHits() {
        var survivingBullets: [Entity] = []

        for bullet in bullets {
            if let hit = enemies.firstIndex(where: { enemy in
                abs(enemy.x - bullet.x) < 0.055 && abs(enemy.y - bullet.y) < 0.05
            }) {
                enemies.remove(at: hit)
                kills += 1
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else {
                survivingBullets.append(bullet)
            }
        }

        bullets = survivingBullets
    }
}

// MARK: - Screen

struct DoomProgressScreen: View {

    /// How far the real job has got, 0-1.
    let jobFraction: Double
    /// Whether the real job has stopped, successfully or not.
    let jobFinished: Bool
    let onLeave: () -> Void

    @StateObject private var game = ShooterGame()

    /// The number the whole feature exists to hold back.
    private var reported: Double { min(jobFraction, game.fraction) }

    private var done: Bool { jobFinished && game.isClear }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                readout
                field
                footer
            }
        }
        .onAppear { game.start() }
        .onDisappear { game.stop() }
    }

    // MARK: Readout

    private var readout: some View {
        VStack(spacing: 8) {
            HStack {
                Text(done ? "CLEAR" : "SIGNING")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(done ? .green : .red)
                Spacer()
                Text(verbatim: "\(game.kills) / \(ShooterGame.killsToClear)")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.12))
                    Rectangle()
                        .fill(LinearGradient(colors: [.red, .orange],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * reported)
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())

            HStack {
                Text(status)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if game.leaks > 0 {
                    Text(verbatim: "LEAKED \(game.leaks)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.red.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 56)
        .padding(.bottom, 12)
    }

    private var status: String {
        if done { return "BOTH HALVES DONE" }
        if game.isClear { return "WAITING ON THE SIGNER" }
        if jobFinished { return "SIGNER DONE - THE BAR IS ON YOU NOW" }
        return "THE BAR MOVES WHILE YOU DO"
    }

    // MARK: Field

    private var field: some View {
        GeometryReader { geo in
            Canvas { context, size in
                // Reading `frame` here is what ties the drawing to the clock.
                _ = game.frame

                for enemy in game.enemies {
                    let rect = CGRect(x: enemy.x * size.width - 11,
                                      y: enemy.y * size.height - 11,
                                      width: 22, height: 22)
                    context.fill(Path(ellipseIn: rect), with: .color(.red))
                    context.fill(Path(ellipseIn: rect.insetBy(dx: 7, dy: 7)),
                                 with: .color(.black))
                }

                for bullet in game.bullets {
                    let rect = CGRect(x: bullet.x * size.width - 2,
                                      y: bullet.y * size.height - 7,
                                      width: 4, height: 14)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2),
                                 with: .color(.yellow))
                }

                var ship = Path()
                let px = game.player.x * size.width
                let py = game.player.y * size.height
                ship.move(to: CGPoint(x: px, y: py - 16))
                ship.addLine(to: CGPoint(x: px - 14, y: py + 12))
                ship.addLine(to: CGPoint(x: px + 14, y: py + 12))
                ship.closeSubpath()
                context.fill(ship, with: .color(.green))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        game.aim(at: value.location.x / geo.size.width)
                    }
            )
        }
        .background(Color.black)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if done {
                Button(action: onLeave) {
                    Text("Take the app")
                        .font(.system(size: 15, weight: .heavy, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.green))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }

            // Always present. The signing carries on either way; leaving only
            // gives you the ordinary progress sheet back.
            Button("Abandon the shooter", action: onLeave)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 34)
        .padding(.top, 12)
    }
}
