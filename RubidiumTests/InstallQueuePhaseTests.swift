//
//  InstallQueuePhaseTests.swift
//  RubidiumTests
//
//  Which half of a run the queue is in.
//
//  This is the one thing the queue screen has to get right. The two passes ask
//  opposite things of the user - the first needs nobody, the second needs a tap
//  per app - so telling them apart is what decides whether the screen says "go
//  and do something else" or "stay here". Getting it backwards either strands
//  someone watching a progress bar for ten minutes or sends them away in the
//  middle of the prompts.
//

import XCTest
@testable import Rubidium

@MainActor
final class InstallQueuePhaseTests: XCTestCase {

    // MARK: Fixtures

    private func entry(_ state: QueuedInstall.State) -> QueuedInstall {
        var entry = QueuedInstall(displayName: "Example",
                                  bundleIdentifier: "com.example.app",
                                  origin: .original(UUID()))
        entry.state = state
        return entry
    }

    private func phase(_ states: [QueuedInstall.State], running: Bool) -> InstallQueue.Phase {
        InstallQueue.phase(entries: states.map(entry), isRunning: running)
    }

    // MARK: Not running

    func testAnEmptyQueueIsIdle() {
        XCTAssertEqual(phase([], running: false), .idle)
    }

    func testAQueueThatHasNotStartedIsIdle() {
        XCTAssertEqual(phase([.waiting, .waiting], running: false), .idle)
    }

    func testEverythingTerminalIsFinished() {
        XCTAssertEqual(phase([.done, .failed("No")], running: false), .finished)
    }

    /// A stopped run that still has staged apps in it is not finished - those
    /// are signed and installable, and the Start button should come back.
    func testAStoppedRunWithStagedAppsLeftIsIdleRatherThanFinished() {
        XCTAssertEqual(phase([.done, .staged], running: false), .idle)
    }

    // MARK: Running

    func testAnythingLeftToDownloadOrSignIsStaging() {
        XCTAssertEqual(phase([.signing, .waiting], running: true), .staging)
        XCTAssertEqual(phase([.downloading, .staged], running: true), .staging)
        // Even behind apps that have already been handed over: a later entry
        // still to be signed means the prompts are not continuous yet.
        XCTAssertEqual(phase([.done, .waiting], running: true), .staging)
    }

    /// The moment that matters: the last signature lands and the screen has to
    /// stop telling the user they can leave.
    func testOnceEverythingIsSignedTheRunIsInstalling() {
        XCTAssertEqual(phase([.staged, .staged], running: true), .installing)
        XCTAssertEqual(phase([.done, .installing, .staged], running: true), .installing)
    }

    /// A failure during staging does not hold the second pass open. Whatever
    /// was signed still has to be installed.
    func testAFailedEntryDoesNotKeepTheRunInStaging() {
        XCTAssertEqual(phase([.failed("Not enough free space."), .staged], running: true),
                       .installing)
    }

    // MARK: State

    /// `.staged` counts as outstanding work; an entry that stops there has not
    /// been installed, and the queue's own counters have to say so.
    func testStagedIsNotTerminal() {
        XCTAssertFalse(QueuedInstall.State.staged.isTerminal)
        XCTAssertTrue(QueuedInstall.State.done.isTerminal)
        XCTAssertTrue(QueuedInstall.State.failed("No").isTerminal)
    }
}
