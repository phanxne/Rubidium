//
//  TLSTrustProbeTests.swift
//  RubidiumTests
//
//  The probe's job is to answer, not to hang. Both of these guard the part that
//  is easy to get wrong: a connection that never reaches `.ready` has to resolve
//  as a failure, through whichever of the two racing paths gets there first.
//

import XCTest
@testable import Rubidium

final class TLSTrustProbeTests: XCTestCase {

    /// Nothing is listening, so the connection is refused. The probe must come
    /// back with that rather than sitting on the continuation - an install
    /// blocked behind a probe that never returns is worse than the silent
    /// failure this exists to replace.
    func testRefusedConnectionFails() async throws {
        // Port 1 on loopback: privileged, and nothing binds it in a test run.
        let result = await TLSTrustProbe.verify(hostname: "127.0.0.1", port: 1, timeout: 5)

        switch result {
        case .success:
            XCTFail("A handshake against a closed port must not report success.")
        case .failure:
            break
        }
    }

    /// A hostname that does not resolve cannot produce a handshake either way.
    func testUnresolvableHostFails() async throws {
        let host = "no-such-host.\(UUID().uuidString).invalid"
        let result = await TLSTrustProbe.verify(hostname: host, port: 443, timeout: 5)

        switch result {
        case .success:
            XCTFail("A handshake against an unresolvable host must not report success.")
        case .failure:
            break
        }
    }

    /// The advice is the only thing the user sees when this fires, and the step
    /// people miss is the second one. Both have to be in it, along with the
    /// hostname, so "check the certificate covers it" is actionable.
    func testAdviceNamesBothTrustStepsAndTheHostname() {
        let advice = TLSTrustProbe.trustAdvice(hostname: "rubidium.backloop.dev")

        XCTAssertTrue(advice.contains("rubidium.backloop.dev"))
        XCTAssertTrue(advice.contains("Certificate Trust Settings"))
        XCTAssertTrue(advice.contains("Settings › Installation"))
    }
}
