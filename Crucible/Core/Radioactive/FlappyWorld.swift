//
//  FlappyWorld.swift
//  Crucible
//
//  The simulation behind Flappy Sign, with no drawing in it.
//
//  Everything is in the original's units: a 288-point-wide playfield with a
//  112-point ground strip along the bottom, gravity in points per second
//  squared, pipes 52 wide with a 100 gap. Working in those numbers rather
//  than in normalised 0-1 fractions is the whole difference between "a bird
//  that falls" and something that feels like the game - the flap impulse, the
//  terminal velocity and the pipe spacing only make sense relative to each
//  other and to the size of the bird.
//
//  The constants are modelled on the original's proportions, not extracted
//  from it, and they were then tuned by playing. The playfield is scaled to
//  the screen's width, so the time between a pipe appearing and reaching the
//  bird matches the original; a phone is proportionally taller than 288x512,
//  and that extra height goes into the sky.
//
//  Time comes in as an argument and the gap positions come from an injected
//  function, which is what makes any of this checkable: a game loop that
//  reads the clock and calls random() can only be tested by playing it.
//

import Foundation
import SwiftUI   // for Angle, which the bird's tilt is expressed in

struct FlappyWorld {

    /// Gaps to clear in one unbroken run.
    static let gapsToClear = 10

    // MARK: Playfield

    static let worldWidth = 288.0
    static let groundHeight = 112.0

    // MARK: Bird

    static let birdX = 60.0
    /// The bird sprite is wider than it is tall, and so is its hit box.
    static let birdHalfWidth = 15.0
    static let birdHalfHeight = 10.0

    static let gravity = 1250.0
    static let flapVelocity = -365.0
    /// Falling speeds up only so far. Without a terminal velocity a long drop
    /// becomes unrecoverable, which is not how the original falls.
    static let terminalVelocity = 430.0

    // MARK: Pipes

    static let pipeWidth = 52.0
    static let pipeGap = 100.0
    /// Distance from one pipe's left edge to the next.
    static let pipeSpacing = 172.0
    static let pipeSpeed = 120.0
    /// Keeps a gap from sitting flush against the sky's top or the ground.
    static let gapMargin = 34.0

    enum Phase: Equatable {
        /// Waiting for the tap that starts a run.
        case waiting
        case playing
        /// Crashed, and falling to the ground. Input is ignored.
        case dying
    }

    struct Pipe: Identifiable, Equatable {
        let id: Int
        var x: Double
        let gapCentre: Double
        var scored = false

        var gapTop: Double { gapCentre - FlappyWorld.pipeGap / 2 }
        var gapBottom: Double { gapCentre + FlappyWorld.pipeGap / 2 }
    }

    enum Event: Equatable {
        case flapped
        case scored
        case died
        /// The bird has finished falling; the next tap starts a new run.
        case ready
        case cleared
    }

    // MARK: State

    /// Height of the visible playfield, ground included, in world points.
    private(set) var visibleHeight = 512.0
    /// Where pipes enter from: the right edge of whatever is actually on
    /// screen, rather than a fixed 288, so they never pop into view.
    private(set) var spawnEdge = FlappyWorld.worldWidth

    private(set) var phase = Phase.waiting
    private(set) var birdY = 200.0
    private(set) var velocity = 0.0
    private(set) var pipes: [Pipe] = []
    private(set) var score = 0
    /// The best run so far. Shown because a run that resets to zero with
    /// nothing to show for it is just a punishment.
    private(set) var best = 0
    private(set) var deaths = 0
    private(set) var isClear = false
    /// How far the ground has scrolled, for drawing it moving.
    private(set) var groundOffset = 0.0

    private var nextPipeID = 0
    private let gapFraction: (Int) -> Double

    /// - Parameter gapFraction: where the gap sits between the highest and
    ///   lowest it is allowed to be, 0-1, for the pipe with that index.
    init(gapFraction: @escaping (Int) -> Double = { _ in Double.random(in: 0...1) }) {
        self.gapFraction = gapFraction
        birdY = 512.0 / 2
    }

    /// Where the ground starts. Everything above this is sky.
    var skyHeight: Double { visibleHeight - Self.groundHeight }

    /// Nose up when climbing, and progressively nose down through a fall -
    /// the original's tell for how much trouble you are in.
    var tilt: Angle {
        // Level while waiting: the idle bird in the original sits flat and
        // bobs, and a bird nose-down before it has taken off reads as broken.
        guard phase != .waiting else { return .zero }
        let fraction = (velocity - Self.flapVelocity)
            / (Self.terminalVelocity - Self.flapVelocity)
        return .degrees(-25 + min(1, max(0, fraction)) * 115)
    }

    var hasStarted: Bool { phase == .playing }

    /// Told by the view what shape the screen is, in world points. Re-centres
    /// a bird that has not taken off yet, so the first run starts from the
    /// middle of the sky rather than wherever 512/2 happened to fall.
    mutating func layout(visibleHeight: Double, spawnEdge: Double) {
        self.visibleHeight = max(Self.groundHeight + Self.pipeGap * 2, visibleHeight)
        self.spawnEdge = max(Self.worldWidth, spawnEdge)
        if phase == .waiting { birdY = skyHeight / 2 }
    }

    // MARK: Input

    mutating func flap() -> Event? {
        guard !isClear else { return nil }

        switch phase {
        case .dying:
            // Falling to the ground is not interruptible. Mashing through a
            // death and straight into the next run is how you end up having
            // started a run you were not ready for.
            return nil
        case .waiting:
            reset()
            phase = .playing
        case .playing:
            break
        }

        velocity = Self.flapVelocity
        return .flapped
    }

    // MARK: Clock

    @discardableResult
    mutating func step(_ dt: TimeInterval) -> [Event] {
        guard !isClear, phase != .waiting else { return [] }

        velocity = min(Self.terminalVelocity, velocity + Self.gravity * dt)
        birdY += velocity * dt

        if phase == .dying { return settleAfterDeath() }

        // The sky's ceiling is a wall, not a blade. The original lets you fly
        // off the top of the screen, and it does not help: the top half of
        // every pipe reaches the ceiling, so holding the bird up there flies
        // it straight into the next one.
        if birdY < Self.birdHalfHeight {
            birdY = Self.birdHalfHeight
            velocity = max(velocity, 0)
        }

        var events: [Event] = []

        groundOffset += Self.pipeSpeed * dt
        for index in pipes.indices { pipes[index].x -= Self.pipeSpeed * dt }
        pipes.removeAll { $0.x < -Self.pipeWidth }

        if pipes.last.map({ $0.x <= spawnEdge - Self.pipeSpacing }) ?? true {
            pipes.append(Pipe(id: nextPipeID,
                              x: spawnEdge,
                              gapCentre: gapCentre(for: nextPipeID)))
            nextPipeID += 1
        }

        // Scored on passing the bird, before collision is checked: clipping
        // the trailing edge of a pipe you have already flown through should
        // still cost you, but the gap you cleared was cleared.
        for index in pipes.indices
        where !pipes[index].scored && pipes[index].x + Self.pipeWidth < Self.birdX {
            pipes[index].scored = true
            score += 1
            events.append(.scored)
            if score >= Self.gapsToClear {
                isClear = true
                events.append(.cleared)
                return events
            }
        }

        if hasCrashed {
            phase = .dying
            deaths += 1
            best = max(best, score)
            // A crash into a pipe stops the bird dead and drops it, as the
            // original does. Hitting the ground skips straight to settled.
            velocity = max(velocity, 0)
            events.append(.died)
        }

        return events
    }

    // MARK: Geometry

    private func gapCentre(for id: Int) -> Double {
        let highest = Self.pipeGap / 2 + Self.gapMargin
        let lowest = skyHeight - Self.pipeGap / 2 - Self.gapMargin
        guard lowest > highest else { return skyHeight / 2 }
        let fraction = min(1, max(0, gapFraction(id)))
        return highest + (lowest - highest) * fraction
    }

    private var hasCrashed: Bool {
        if birdY + Self.birdHalfHeight >= skyHeight { return true }

        return pipes.contains { pipe in
            let overlapsHorizontally = pipe.x < Self.birdX + Self.birdHalfWidth
                && pipe.x + Self.pipeWidth > Self.birdX - Self.birdHalfWidth
            guard overlapsHorizontally else { return false }
            return birdY - Self.birdHalfHeight < pipe.gapTop
                || birdY + Self.birdHalfHeight > pipe.gapBottom
        }
    }

    /// The fall after a crash. Nothing else moves - the pipes stop with the
    /// bird - and once it is down, the run is cleared away.
    private mutating func settleAfterDeath() -> [Event] {
        guard birdY + Self.birdHalfHeight >= skyHeight else { return [] }
        birdY = skyHeight - Self.birdHalfHeight
        phase = .waiting
        return [.ready]
    }

    private mutating func reset() {
        score = 0
        birdY = skyHeight / 2
        velocity = 0
        pipes = []
        groundOffset = 0
    }
}
