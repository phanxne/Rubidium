//
//  GetStartedTests.swift
//  RubidiumTests
//
//  What first run asks of someone, when it appears, and where an empty
//  Installed tab sends them.
//

import XCTest
@testable import Rubidium

final class GetStartedTests: XCTestCase {

    private func state(repositories: Int = 0,
                       certificate: Bool = false,
                       installation: Bool = false) -> SetupState {
        SetupState(repositoryCount: repositories,
                   hasUsableCertificate: certificate,
                   installationReady: installation)
    }

    // MARK: Steps

    func testStepsRunInOrderAndSkipWhatIsDone() {
        XCTAssertEqual(state().nextStep, .repository)
        XCTAssertEqual(state(repositories: 1).nextStep, .certificate)
        XCTAssertEqual(state(certificate: true).nextStep, .repository)
        XCTAssertEqual(state(repositories: 2, certificate: true).nextStep, .installation)
        XCTAssertNil(state(repositories: 1, certificate: true, installation: true).nextStep)
    }

    // MARK: Showing on launch

    func testShowsOnAFreshInstall() {
        XCTAssertTrue(GetStarted.showsOnLaunch(hasSeen: false, state: state()))
    }

    func testNeverShowsAgainOnceSeenOrSkipped() {
        XCTAssertFalse(GetStarted.showsOnLaunch(hasSeen: true, state: state()))
    }

    /// Someone updating who already set the app up is not new to it.
    func testDoesNotShowToSomeoneAlreadySetUp() {
        XCTAssertFalse(GetStarted.showsOnLaunch(hasSeen: false, state: state(repositories: 1)))
        XCTAssertFalse(GetStarted.showsOnLaunch(hasSeen: false, state: state(certificate: true)))
    }

    // MARK: Installation

    func testFullyLocalIsReadyOnlyOnceTrusted() {
        XCTAssertTrue(GetStarted.installationReady(method: .fullyLocal, endpoint: nil,
                                                   trust: .trusted, isSimulator: false))
        XCTAssertFalse(GetStarted.installationReady(method: .fullyLocal, endpoint: nil,
                                                    trust: .unknown, isSimulator: false))
        XCTAssertFalse(GetStarted.installationReady(method: .fullyLocal, endpoint: nil,
                                                    trust: .untrusted("no"), isSimulator: false))
    }

    func testSemiLocalIsReadyOnceItHasAnHTTPSEndpoint() {
        XCTAssertTrue(GetStarted.installationReady(method: .semiLocal,
                                                   endpoint: "https://example.com/genPlist",
                                                   trust: .unknown, isSimulator: false))
        XCTAssertFalse(GetStarted.installationReady(method: .semiLocal, endpoint: "",
                                                    trust: .trusted, isSimulator: false))
        XCTAssertFalse(GetStarted.installationReady(method: .semiLocal,
                                                    endpoint: "http://example.com/genPlist",
                                                    trust: .trusted, isSimulator: false))
    }

    /// The simulator installs through sim-installd and needs no setup.
    func testTheSimulatorNeedsNoInstallationSetup() {
        XCTAssertTrue(GetStarted.installationReady(method: .fullyLocal, endpoint: nil,
                                                   trust: .unknown, isSimulator: true))
    }

    // MARK: Empty Installed tab

    func testEmptyInstalledLeadsToTheNextUsefulPlace() {
        XCTAssertEqual(GetStarted.installedNextStep(libraryCount: 0, repositoryCount: 0),
                       .addRepository)
        XCTAssertEqual(GetStarted.installedNextStep(libraryCount: 0, repositoryCount: 3),
                       .discover)
        XCTAssertEqual(GetStarted.installedNextStep(libraryCount: 1, repositoryCount: 0),
                       .library)
        XCTAssertEqual(GetStarted.installedNextStep(libraryCount: 2, repositoryCount: 3),
                       .library)
    }
}
