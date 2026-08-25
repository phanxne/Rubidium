//
//  FlappyWorldTests.swift
//  CrucibleTests
//

import XCTest
@testable import Crucible

final class FlappyWorldTests: XCTestCase {

    private let dt = 1.0 / 60

    /// A world whose gaps all sit dead centre, so a test can fly a straight
    /// line through them.
    private func centred() -> FlappyWorld {
        FlappyWorld(gapCentre: { _ in 0.5 })
    }

    /// Runs the clock, flapping whenever the bird has sunk below the gap
    /// centre. Crude, but it is how the game is actually played.
    ///
    /// The `!hasStarted` clause is what lets it carry on after a death: the
    /// world freezes there waiting for a tap, and a helper that only flaps on
    /// height would sit at the frozen centre line forever.
    @discardableResult
    private func fly(_ world: inout FlappyWorld, seconds: Double) -> [FlappyWorld.Event] {
        var events: [FlappyWorld.Event] = []
        var elapsed = 0.0
        while elapsed < seconds && !world.isClear {
            if !world.hasStarted || world.birdY > 0.5 { world.flap() }
            events += world.step(dt)
            elapsed += dt
        }
        return events
    }

    /// Lets go of the controls until the bird hits something. Bounded, so a
    /// world that stops moving fails the test rather than hanging it.
    private func fallUntilDead(_ world: inout FlappyWorld) {
        let deathsBefore = world.deaths
        world.flap()
        for _ in 0..<6000 where world.deaths == deathsBefore { world.step(dt) }
        XCTAssertEqual(world.deaths, deathsBefore + 1, "the bird never crashed")
    }

    func testNothingMovesBeforeTheFirstFlap() {
        var world = centred()
        for _ in 0..<600 { world.step(dt) }
        XCTAssertEqual(world.birdY, 0.5, accuracy: 0.0001)
        XCTAssertEqual(world.deaths, 0, "an idle screen must not rack up deaths")
        XCTAssertTrue(world.pipes.isEmpty)
    }

    func testGravityPullsTheBirdDown() {
        var world = centred()
        // The flap that starts the world also sends the bird up, so let its
        // upward velocity run out before measuring the fall.
        world.flap()
        for _ in 0..<30 { world.step(dt) }
        let start = world.birdY
        world.step(dt)
        XCTAssertGreaterThan(world.birdY, start)
    }

    func testFlappingSendsItUp() {
        var world = centred()
        world.flap()
        let start = world.birdY
        world.step(dt)
        XCTAssertLessThan(world.birdY, start)
    }

    func testFlappingOnceAndThenNothingCrashesIntoTheFloor() {
        var world = centred()
        world.flap()
        for _ in 0..<600 where !world.isClear { world.step(dt) }
        XCTAssertGreaterThan(world.deaths, 0)
    }

    func testDeathPutsItBackToWaiting() {
        var world = centred()
        fallUntilDead(&world)
        XCTAssertFalse(world.hasStarted)
        // And stays put until the player is ready again.
        for _ in 0..<600 { world.step(dt) }
        XCTAssertEqual(world.deaths, 1)
    }

    func testHoldingTheCeilingIsNotAStrategy() {
        // Flapping every frame pins the bird to the top. If the ceiling were
        // survivable, the whole ritual would be passable by mashing.
        var world = centred()
        for _ in 0..<600 where !world.isClear {
            world.flap()
            world.step(dt)
        }
        XCTAssertGreaterThan(world.deaths, 0)
    }

    func testFlyingThroughGapsScores() {
        var world = centred()
        let events = fly(&world, seconds: 8)
        XCTAssertTrue(events.contains(.scored))
        XCTAssertEqual(world.deaths, 0, "a centred gap should be survivable")
    }

    func testClearingTakesTheFullRun() {
        var world = centred()
        fly(&world, seconds: 60)
        XCTAssertTrue(world.isClear)
        XCTAssertEqual(world.score, FlappyWorld.gapsToClear)
    }

    func testDeathResetsTheScoreButRemembersTheBest() {
        var world = centred()
        fly(&world, seconds: 8)
        let reached = world.score
        XCTAssertGreaterThan(reached, 0)

        // Stop flying: gravity does the rest. Pipes keep coming while the
        // bird falls, so the score can tick up once more on the way down -
        // hence "at least what it had reached", not "exactly".
        fallUntilDead(&world)

        XCTAssertEqual(world.score, 0)
        XCTAssertGreaterThanOrEqual(world.best, reached)
        XCTAssertTrue(world.pipes.isEmpty, "a fresh run starts with a clean field")
        XCTAssertEqual(world.birdY, 0.5, accuracy: 0.0001)
    }

    func testPipesDoNotGetEasier() {
        // The blurb says the pipes do not get easier. Gap height is a
        // constant, so the only way that could become false is if something
        // started varying it - this pins it.
        var world = centred()
        fly(&world, seconds: 30)
        for pipe in world.pipes {
            XCTAssertEqual(pipe.gapBottom - pipe.gapTop, FlappyWorld.gapHeight, accuracy: 0.0001)
        }
    }

    func testClearedWorldIgnoresFurtherInput() {
        var world = centred()
        fly(&world, seconds: 60)
        XCTAssertTrue(world.isClear)
        let settled = world.birdY
        world.flap()
        XCTAssertEqual(world.step(dt), [])
        XCTAssertEqual(world.birdY, settled, accuracy: 0.0001)
    }

    func testClearingIsAnnouncedExactlyOnce() {
        var world = centred()
        let events = fly(&world, seconds: 60)
        XCTAssertEqual(events.filter { $0 == .cleared }.count, 1)
    }
}
