//
//  FlappyWorldTests.swift
//  RubidiumTests
//

import XCTest
@testable import Rubidium

final class FlappyWorldTests: XCTestCase {

    private let dt = 1.0 / 60

    /// A world whose gaps all sit dead centre, so a test can fly a straight
    /// line through them, laid out like a phone rather than like 288x512.
    private func centred() -> FlappyWorld {
        var world = FlappyWorld(gapFraction: { _ in 0.5 })
        world.layout(visibleHeight: 626, spawnEdge: 288)
        return world
    }

    /// Flies the thing, badly but well enough: aim at the gap of the next
    /// pipe that has not been passed, and flap whenever the bird has sunk a
    /// little below it.
    ///
    /// A flap is worth about 53 points of climb, so holding station just
    /// under the gap centre keeps the whole oscillation inside a 100-point
    /// gap. Aiming at the middle of the sky - which was enough when the gap
    /// was a third of the screen - flies straight into a pipe now.
    ///
    /// It also taps through the waiting state, which is what lets it carry on
    /// after a death.
    @discardableResult
    private func fly(_ world: inout FlappyWorld, seconds: Double) -> [FlappyWorld.Event] {
        var events: [FlappyWorld.Event] = []
        var elapsed = 0.0
        while elapsed < seconds && !world.isClear {
            let target = world.pipes.first { !$0.scored }?.gapCentre ?? world.skyHeight / 2
            if world.phase == .waiting || world.birdY > target + 18 {
                if let event = world.flap() { events.append(event) }
            }
            events += world.step(dt)
            elapsed += dt
        }
        return events
    }

    /// Lets go of the controls until the bird has crashed and settled.
    /// Bounded, so a world that stops moving fails rather than hangs.
    private func fallUntilDead(_ world: inout FlappyWorld) {
        let deathsBefore = world.deaths
        if world.phase == .waiting { _ = world.flap() }
        for _ in 0..<6000 where world.deaths == deathsBefore { world.step(dt) }
        XCTAssertEqual(world.deaths, deathsBefore + 1, "the bird never crashed")
        for _ in 0..<6000 where world.phase == .dying { world.step(dt) }
        XCTAssertEqual(world.phase, .waiting, "the bird never settled")
    }

    // MARK: Waiting

    func testNothingMovesBeforeTheFirstFlap() {
        var world = centred()
        for _ in 0..<600 { world.step(dt) }
        XCTAssertEqual(world.birdY, world.skyHeight / 2, accuracy: 0.001)
        XCTAssertEqual(world.deaths, 0, "an idle screen must not rack up deaths")
        XCTAssertTrue(world.pipes.isEmpty)
    }

    func testLayoutCentresABirdThatHasNotTakenOff() {
        var world = FlappyWorld(gapFraction: { _ in 0.5 })
        world.layout(visibleHeight: 900, spawnEdge: 400)
        XCTAssertEqual(world.birdY, world.skyHeight / 2, accuracy: 0.001)
    }

    // MARK: Physics

    func testGravityPullsTheBirdDown() {
        var world = centred()
        // The flap that starts the world also sends the bird up, so let its
        // upward velocity run out before measuring the fall.
        _ = world.flap()
        for _ in 0..<30 { world.step(dt) }
        let start = world.birdY
        world.step(dt)
        XCTAssertGreaterThan(world.birdY, start)
    }

    func testFlappingSendsItUp() {
        var world = centred()
        _ = world.flap()
        let start = world.birdY
        world.step(dt)
        XCTAssertLessThan(world.birdY, start)
    }

    func testFallingSpeedIsCapped() {
        var world = centred()
        _ = world.flap()
        for _ in 0..<600 where world.phase == .playing { world.step(dt) }
        XCTAssertLessThanOrEqual(world.velocity, FlappyWorld.terminalVelocity + 0.001)
    }

    func testTheBirdTiltsUpOnAFlapAndDownInAFall() {
        var world = centred()
        _ = world.flap()
        world.step(dt)
        XCTAssertLessThan(world.tilt.degrees, 0, "nose up while climbing")

        for _ in 0..<60 where world.phase == .playing { world.step(dt) }
        XCTAssertGreaterThan(world.tilt.degrees, 45, "nose down in a dive")
    }

    // MARK: Crashing

    func testFlappingOnceAndThenNothingCrashesIntoTheGround() {
        var world = centred()
        _ = world.flap()
        for _ in 0..<600 where !world.isClear { world.step(dt) }
        XCTAssertGreaterThan(world.deaths, 0)
    }

    func testTheCeilingIsAWallNotABlade() {
        // Flapping every frame pins the bird to the top of the sky. In the
        // original that is survivable - and useless, because the pipes still
        // come. Killing on contact would be the wrong game.
        // Short enough that the first pipe has not reached the bird yet -
        // flying into that one is a different test.
        var world = centred()
        for _ in 0..<60 {
            _ = world.flap()
            world.step(dt)
        }
        XCTAssertEqual(world.deaths, 0, "the ceiling must not kill")
        XCTAssertEqual(world.birdY, FlappyWorld.birdHalfHeight, accuracy: 0.001,
                       "the bird should be pinned against the ceiling, not through it")
    }

    func testMashingStillFliesIntoAPipe() {
        // The ceiling being survivable must not make the ritual passable by
        // mashing: the top of every pipe reaches it.
        var world = centred()
        for _ in 0..<3600 where world.deaths == 0 {
            _ = world.flap()
            world.step(dt)
        }
        XCTAssertGreaterThan(world.deaths, 0, "mashing must not survive the pipes")
        XCTAssertLessThan(world.best, FlappyWorld.gapsToClear)
    }

    func testDyingIsNotInterruptible() {
        var world = centred()
        _ = world.flap()
        while world.phase == .playing { world.step(dt) }
        XCTAssertEqual(world.phase, .dying)
        XCTAssertNil(world.flap(), "a tap during the fall must not restart the run")
    }

    func testDeathPutsItBackToWaiting() {
        var world = centred()
        fallUntilDead(&world)
        XCTAssertEqual(world.phase, .waiting)
        // And stays put until the player is ready again.
        for _ in 0..<600 { world.step(dt) }
        XCTAssertEqual(world.deaths, 1)
    }

    func testDeathResetsTheScoreButRemembersTheBest() {
        var world = centred()
        fly(&world, seconds: 12)
        let reached = world.score
        XCTAssertGreaterThan(reached, 0)

        // Stop flying: gravity does the rest. Pipes keep coming while the
        // bird falls, so the score can tick up once more on the way down -
        // hence "at least what it had reached", not "exactly".
        fallUntilDead(&world)
        XCTAssertGreaterThanOrEqual(world.best, reached)

        // The score and the field are cleared when the next run starts.
        _ = world.flap()
        XCTAssertEqual(world.score, 0)
        XCTAssertTrue(world.pipes.isEmpty, "a fresh run starts with a clean field")
        XCTAssertEqual(world.birdY, world.skyHeight / 2, accuracy: 0.001)
    }

    // MARK: Scoring

    func testFlyingThroughGapsScores() {
        var world = centred()
        let events = fly(&world, seconds: 12)
        XCTAssertTrue(events.contains(.scored))
        XCTAssertEqual(world.deaths, 0, "a centred gap should be survivable")
    }

    func testClearingTakesTheFullRun() {
        var world = centred()
        fly(&world, seconds: 120)
        XCTAssertTrue(world.isClear)
        XCTAssertEqual(world.score, FlappyWorld.gapsToClear)
    }

    func testClearingIsAnnouncedExactlyOnce() {
        var world = centred()
        let events = fly(&world, seconds: 120)
        XCTAssertEqual(events.filter { $0 == .cleared }.count, 1)
    }

    func testClearedWorldIgnoresFurtherInput() {
        var world = centred()
        fly(&world, seconds: 120)
        XCTAssertTrue(world.isClear)
        let settled = world.birdY
        XCTAssertNil(world.flap())
        XCTAssertEqual(world.step(dt), [])
        XCTAssertEqual(world.birdY, settled, accuracy: 0.001)
    }

    // MARK: Difficulty

    func testPipesDoNotGetEasier() {
        // The blurb says the pipes do not get easier. Gap height is a
        // constant, so the only way that could become false is if something
        // started varying it - this pins it.
        var world = centred()
        fly(&world, seconds: 60)
        for pipe in world.pipes {
            XCTAssertEqual(pipe.gapBottom - pipe.gapTop, FlappyWorld.pipeGap, accuracy: 0.001)
        }
    }

    func testEveryGapIsReachable() {
        // A gap flush against the ground or the ceiling is not a gap, it is a
        // wall. Sweep the whole range the injected function can produce.
        for step in 0...20 {
            var world = FlappyWorld(gapFraction: { _ in Double(step) / 20 })
            world.layout(visibleHeight: 626, spawnEdge: 288)
            _ = world.flap()
            world.step(dt)
            let pipe = world.pipes[0]
            XCTAssertGreaterThanOrEqual(pipe.gapTop, FlappyWorld.gapMargin - 0.001)
            XCTAssertLessThanOrEqual(pipe.gapBottom, world.skyHeight - FlappyWorld.gapMargin + 0.001)
        }
    }

    func testPipesAreEvenlySpaced() {
        var world = centred()
        fly(&world, seconds: 30)
        let sorted = world.pipes.sorted { $0.x < $1.x }
        for (left, right) in zip(sorted, sorted.dropFirst()) {
            XCTAssertEqual(right.x - left.x, FlappyWorld.pipeSpacing, accuracy: 3)
        }
    }
}
