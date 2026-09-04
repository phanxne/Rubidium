//
//  TiltMath.swift
//  Rubidium
//
//  The angle behind the Tilted Signing Engine, pulled out of `TiltReader` so
//  it can be tested without CoreMotion.
//

import Foundation

enum TiltMath {

    /// How far off flat the device is, in degrees, taking the worse of roll
    /// and pitch. Either one alone can tip the device past the limit, so the
    /// bigger of the two is what matters, not their average.
    static func maxTiltDegrees(roll: Double, pitch: Double) -> Double {
        max(abs(roll), abs(pitch)) * 180 / .pi
    }
}

/// A cancellation flag shared between the main actor (which decides to trip
/// it) and zsign's dedicated background queue (which has to read it from
/// inside a progress callback). Neither side owns the other's thread, so this
/// is a lock rather than a `@MainActor` property.
final class SignCancelFlag: @unchecked Sendable {

    private let lock = NSLock()
    private var tripped = false

    var isTripped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tripped
    }

    func trip() {
        lock.lock()
        tripped = true
        lock.unlock()
    }
}
