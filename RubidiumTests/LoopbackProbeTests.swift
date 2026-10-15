//
//  LoopbackProbeTests.swift
//  RubidiumTests
//

import XCTest
@testable import Rubidium

final class LoopbackProbeTests: XCTestCase {

    /// Where loopback works the whole probe passes, and it says so for each route.
    func testEveryRoutePassesWhereLoopbackWorks() async {
        let steps = await LoopbackProbe.run(hostname: "localhost")
        let failures = steps.filter { !$0.passed }.map { "\($0.title): \($0.detail)" }
        XCTAssertTrue(failures.isEmpty, "\(failures)")
        XCTAssertTrue(steps.contains { $0.title.hasPrefix("BSD socket") })
        XCTAssertTrue(steps.contains { $0.title.hasPrefix("Network.framework") })
    }

    /// A route that cannot be used must be reported, not waited on forever: the
    /// probe is the thing that tells somebody the phone cannot reach itself, so it
    /// must finish when the phone cannot.
    func testTheWholeProbeFinishesQuickly() async {
        let started = Date()
        _ = await LoopbackProbe.run(hostname: "localhost")
        XCTAssertLessThan(Date().timeIntervalSince(started), 25)
    }
}
