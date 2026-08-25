//
//  FlappyWorld.swift
//  Crucible
//
//  The simulation behind Flappy Sign, with no drawing in it.
//
//  Positions are normalised 0-1 on both axes, so the physics is resolution
//  independent and the Canvas only scales at draw time. Time comes in as an
//  argument and the gap positions come from an injected function, which is
//  what makes any of this checkable: a game loop that reads the clock and
//  calls random() can only be tested by playing it.
//
//  The pipes genuinely do not get easier, and they do not get harder either.
//  Gap height, spacing and speed are constants. Flappy Bird's difficulty was
//  always the player, not the level.
//

import Foundation

struct FlappyWorld {

    /// Gaps to clear in one unbroken run.
    static let gapsToClear = 10

    static let gapHeight = 0.30
    static let pipeSpeed = 0.35
    /// Horizontal distance between one pipe and the next.
    static let pipeSpacing = 0.72
    static let gravity = 1.9
    /// Applied on a flap. Negative because y grows downward.
    static let flapVelocity = -0.62
    static let birdX = 0.28
    static let birdRadius = 0.028
    static let pipeHalfWidth = 0.055

    struct Pipe: Identifiable, Equatable {
        let id: Int
        var x: Double
        let gapCentre: Double
        var scored = false

        var gapTop: Double { gapCentre - FlappyWorld.gapHeight / 2 }
        var gapBottom: Double { gapCentre + FlappyWorld.gapHeight / 2 }
    }

    enum Event: Equatable {
        case scored
        case died
        case cleared
    }

    private(set) var birdY = 0.5
    private(set) var velocity = 0.0
    private(set) var pipes: [Pipe] = []
    private(set) var score = 0
    /// The best run so far. Shown because a run that resets to zero with
    /// nothing to show for it is just a punishment.
    private(set) var best = 0
    private(set) var deaths = 0
    private(set) var isClear = false
    /// Nothing moves until the first flap.
    ///
    /// Without this the bird starts falling the instant the screen appears,
    /// and the death counter is at a dozen before anyone has finished reading
    /// what the rules are. Dying puts it back to waiting, which is also how
    /// the game this is stolen from behaves.
    private(set) var hasStarted = false

    private var nextPipeID = 0
    private let gapCentre: (Int) -> Double

    /// - Parameter gapCentre: where the gap sits for the pipe with that index.
    ///   Kept far enough from the edges that a gap is always reachable.
    init(gapCentre: @escaping (Int) -> Double = { _ in Double.random(in: 0.28...0.72) }) {
        self.gapCentre = gapCentre
    }

    mutating func flap() {
        guard !isClear else { return }
        hasStarted = true
        velocity = Self.flapVelocity
    }

    @discardableResult
    mutating func step(_ dt: TimeInterval) -> [Event] {
        guard !isClear, hasStarted else { return [] }
        var events: [Event] = []

        velocity += Self.gravity * dt
        birdY += velocity * dt

        for index in pipes.indices { pipes[index].x -= Self.pipeSpeed * dt }
        pipes.removeAll { $0.x < -Self.pipeHalfWidth * 2 }

        if pipes.last.map({ $0.x <= 1.0 - Self.pipeSpacing }) ?? true {
            pipes.append(Pipe(id: nextPipeID, x: 1.0, gapCentre: gapCentre(nextPipeID)))
            nextPipeID += 1
        }

        // Scored on passing the bird, before collision is checked: clipping
        // the trailing edge of a pipe you have already flown through should
        // still cost you, but the gap you cleared was cleared.
        for index in pipes.indices where !pipes[index].scored && pipes[index].x < Self.birdX {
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
            die()
            events.append(.died)
        }

        return events
    }

    /// The ceiling counts as much as the floor. Flappy Bird let you scrape the
    /// top; letting that stand here would make the whole thing passable by
    /// holding the screen down.
    private var hasCrashed: Bool {
        if birdY - Self.birdRadius <= 0 || birdY + Self.birdRadius >= 1 { return true }

        return pipes.contains { pipe in
            let overlapsHorizontally =
                abs(pipe.x - Self.birdX) < Self.pipeHalfWidth + Self.birdRadius
            guard overlapsHorizontally else { return false }
            return birdY - Self.birdRadius < pipe.gapTop
                || birdY + Self.birdRadius > pipe.gapBottom
        }
    }

    private mutating func die() {
        deaths += 1
        hasStarted = false
        best = max(best, score)
        score = 0
        birdY = 0.5
        velocity = 0
        pipes = []
    }
}
