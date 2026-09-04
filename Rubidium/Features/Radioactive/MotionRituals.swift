//
//  MotionRituals.swift
//  Rubidium
//
//  The rituals that read hardware: shaking, battery, heat, and attitude.
//
//  CoreMotion's raw sensors (accelerometer, gyroscope, device motion) need no
//  usage description and no permission prompt - only CMMotionActivityManager
//  and CMPedometer do, and nothing here uses those. Battery level needs
//  monitoring switched on, which is free and reversible.
//

import Combine
import CoreMotion
import SwiftUI
import UIKit

// MARK: - Jerk to Install

/// Ten unbroken seconds of shaking.
///
/// "Unbroken" is the whole difficulty: the counter only advances while the
/// device is actually moving hard, and a pause long enough to be deliberate
/// resets it to zero.
struct JerkRitual: View {

    let onPass: () -> Void

    /// Total g-force at rest is 1.0 (gravity). Anything past this is the user
    /// doing something, not the phone sitting on a table.
    private static let shakeThreshold = 2.2
    private static let requiredSeconds = 10.0
    /// A brief dip below the threshold happens at the top of every shake, so
    /// only a pause longer than this counts as stopping.
    private static let graceSeconds = 0.35

    @StateObject private var motion = MotionReader()
    @State private var accumulated = 0.0
    @State private var lastShakeAt: Date?
    @State private var didPass = false

    var body: some View {
        RitualScaffold(feature: .jerkToInstall,
                       headline: "Shake it",
                       explanation: "Ten seconds of continuous shaking. Stop for more than "
                                  + "a moment and it starts over.") {
            VStack(spacing: 14) {
                ProgressView(value: min(accumulated / Self.requiredSeconds, 1))
                    .tint(.yellow)

                Text(accumulated <= 0
                     ? "Waiting"
                     : String(format: "%.1fs of %.0fs", accumulated, Self.requiredSeconds))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(accumulated > 0 ? .primary : .secondary)

                Text(motion.isAvailable
                     ? "Magnitude \(String(format: "%.2f", motion.magnitude))g"
                     : "No accelerometer on this device.")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if !motion.isAvailable {
                    Button("Skip", action: pass)
                        .buttonStyle(.bordered)
                }
            }
        }
        .onAppear { motion.start() }
        .onDisappear { motion.stop() }
        .onReceive(motion.tick) { _ in advance() }
    }

    private func advance() {
        guard !didPass, motion.isAvailable else { return }
        let now = Date()

        if motion.magnitude >= Self.shakeThreshold {
            if let last = lastShakeAt {
                accumulated += min(now.timeIntervalSince(last), Self.graceSeconds)
            }
            lastShakeAt = now
        } else if let last = lastShakeAt, now.timeIntervalSince(last) > Self.graceSeconds {
            accumulated = 0
            lastShakeAt = nil
        }

        if accumulated >= Self.requiredSeconds { pass() }
    }

    private func pass() {
        guard !didPass else { return }
        didPass = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onPass()
    }
}

// MARK: - Tilted Signing Engine

/// A rehearsal of the real duringJob monitor - see `SigningService.sign`'s
/// `isCancelled` parameter and `SignSheet` for what actually happens to a
/// live job. This view has no job behind it, so it stands in a fake one: a
/// progress bar that only moves while the device is flat, and resets with a
/// crash the moment it is not.
struct TiltedSigningRitual: View {

    let onPass: () -> Void

    static let limitDegrees = 5.0
    private static let requiredSeconds = 6.0

    @StateObject private var motion = TiltReader()
    @State private var progress = 0.0
    @State private var broken = false
    @State private var didPass = false

    private let clock = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    private var isFlat: Bool { motion.degrees <= Self.limitDegrees }

    var body: some View {
        RitualScaffold(feature: .tiltedSigning,
                       headline: broken ? "Shattered" : (isFlat ? "Holding" : "Too far off flat"),
                       explanation: broken
                         ? "Past \(Int(Self.limitDegrees))°. Starting over."
                         : "Keep the phone flat. \(Int(Self.limitDegrees))° of tilt on either "
                         + "axis breaks it.") {
            VStack(spacing: 14) {
                ProgressView(value: progress / Self.requiredSeconds)
                    .tint(broken ? .red : .yellow)

                Text(motion.isAvailable
                     ? "\(String(format: "%.1f", motion.degrees))° off flat"
                     : "No motion sensor on this device.")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(broken ? .red : (isFlat ? .primary : .orange))

                if !motion.isAvailable {
                    Button("Skip", action: pass)
                        .buttonStyle(.bordered)
                }
            }
        }
        .onAppear { motion.start() }
        .onDisappear { motion.stop() }
        .onReceive(clock) { _ in tick() }
    }

    private func tick() {
        guard !didPass, motion.isAvailable else { return }

        if broken {
            // The crash is shown for one beat before the attempt restarts,
            // same as the real thing losing its extracted payload before it
            // can be started again.
            broken = false
            progress = 0
            return
        }

        if isFlat {
            progress += 1.0 / 30
            if progress >= Self.requiredSeconds { pass() }
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            broken = true
        }
    }

    private func pass() {
        guard !didPass else { return }
        didPass = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onPass()
    }
}

// MARK: - Battery Percentage Tax

/// Below 20%, signing is a luxury: plug in or wait.
struct BatteryRitual: View {

    let onPass: () -> Void

    private static let threshold: Float = 0.20

    @StateObject private var battery = BatteryReader()

    private var satisfied: Bool {
        battery.level < 0 || battery.level >= Self.threshold || battery.isCharging
    }

    var body: some View {
        RitualScaffold(feature: .batteryTax,
                       headline: satisfied ? "Tax paid" : "Battery too low",
                       explanation: satisfied
                         ? "You can afford this one."
                         : "Below 20%, the payload will not be written until the phone is on "
                         + "a charger. Plug in to continue.") {
            VStack(spacing: 14) {
                Text(battery.level < 0
                     ? "Unknown"
                     : "\(Int(battery.level * 100))%")
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(satisfied ? Color.green : Color.orange)

                Label(battery.isCharging ? "Charging" : "On battery",
                      systemImage: battery.isCharging ? "bolt.fill" : "bolt.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Button("Continue", action: onPass)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!satisfied)
            }
        }
        .onAppear { battery.start() }
        .onDisappear { battery.stop() }
    }
}

// MARK: - Thermal Throttle

/// Warms the device until iOS admits it is under thermal load.
///
/// iOS publishes no CPU temperature - `ProcessInfo.thermalState` is a
/// four-level enum and there is no public API for degrees. So "42°C" is not
/// something Rubidium can read or wait for. What it can do is heat the device
/// until the state leaves `.nominal`, which is the same ritual with an honest
/// readout.
struct ThermalRitual: View {

    let onPass: () -> Void

    @StateObject private var furnace = Furnace()

    var body: some View {
        RitualScaffold(feature: .thermalThrottle,
                       headline: furnace.isWarmEnough ? "Warm forged" : "Chip is cold",
                       explanation: furnace.isWarmEnough
                         ? "The binary can be forged."
                         : "Rubidium will not sign a cold binary. Burn some cycles until iOS "
                         + "reports thermal load.") {
            VStack(spacing: 14) {
                Text(furnace.stateLabel)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(furnace.isWarmEnough ? Color.orange : Color.secondary)

                Text("iOS reports thermal state, not degrees. There is no public API for the "
                   + "actual temperature.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)

                if furnace.isBurning {
                    ProgressView().tint(.orange)
                }

                HStack(spacing: 12) {
                    Button(furnace.isBurning ? "Stop" : "Start the furnace") {
                        furnace.isBurning ? furnace.stop() : furnace.start()
                    }
                    .buttonStyle(.bordered)

                    Button("Continue", action: onPass)
                        .buttonStyle(.borderedProminent)
                        .disabled(!furnace.isWarmEnough)
                }
                .controlSize(.large)
            }
        }
        .onDisappear { furnace.stop() }
    }
}

// MARK: - Hardware readers

/// Accelerometer magnitude, published on a timer the views can drive off.
@MainActor
final class MotionReader: ObservableObject {

    @Published private(set) var magnitude: Double = 0

    let tick = PassthroughSubject<Void, Never>()

    private let manager = CMMotionManager()

    var isAvailable: Bool { manager.isAccelerometerAvailable }

    func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 1.0 / 30.0
        manager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            self.magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            self.tick.send()
        }
    }

    func stop() { manager.stopAccelerometerUpdates() }
}

/// How far off flat the device is, in degrees, off device-motion attitude
/// rather than the raw accelerometer - attitude is gyro-fused and does not
/// jitter with every small hand tremor the way raw acceleration does, which
/// matters for a ritual whose whole premise is "small movements count".
@MainActor
final class TiltReader: ObservableObject {

    @Published private(set) var degrees: Double = 0

    private let manager = CMMotionManager()

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let attitude = data?.attitude else { return }
            self.degrees = TiltMath.maxTiltDegrees(roll: attitude.roll, pitch: attitude.pitch)
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}

/// Battery level and charge state.
@MainActor
final class BatteryReader: ObservableObject {

    /// -1 when monitoring is off or the level is genuinely unknown, which is
    /// what UIDevice reports on a simulator.
    @Published private(set) var level: Float = -1
    @Published private(set) var isCharging = false

    private var observers: [NSObjectProtocol] = []
    /// Only turn monitoring back off if it was off when we found it - another
    /// part of the app may be relying on it.
    private var wasMonitoring = false

    func start() {
        wasMonitoring = UIDevice.current.isBatteryMonitoringEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        refresh()

        for name in [UIDevice.batteryLevelDidChangeNotification,
                     UIDevice.batteryStateDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if !wasMonitoring { UIDevice.current.isBatteryMonitoringEnabled = false }
    }

    private func refresh() {
        level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        isCharging = (state == .charging || state == .full)
    }
}

/// Burns CPU until `ProcessInfo.thermalState` leaves `.nominal`.
@MainActor
final class Furnace: ObservableObject {

    @Published private(set) var isBurning = false
    @Published private(set) var state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState

    private var workers: [Thread] = []
    private var observer: NSObjectProtocol?
    private var poll: Task<Void, Never>?

    var isWarmEnough: Bool { state != .nominal }

    var stateLabel: String {
        switch state {
        case .nominal:  return "Nominal"
        case .fair:     return "Fair"
        case .serious:  return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func start() {
        guard !isBurning else { return }
        isBurning = true

        // One thread short of the core count, so the UI still gets scheduled
        // and the Stop button stays tappable.
        let count = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
        for _ in 0..<count {
            let thread = Thread { Self.burn() }
            thread.qualityOfService = .userInitiated
            workers.append(thread)
            thread.start()
        }

        // thermalStateDidChange is not guaranteed to be prompt, so poll too.
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.sync()
            }
        }
    }

    func stop() {
        isBurning = false
        workers.forEach { $0.cancel() }
        workers.removeAll()
        poll?.cancel()
        poll = nil
        sync()
    }

    private func sync() {
        state = ProcessInfo.processInfo.thermalState
        if state != .nominal && isBurning { stop() }
    }

    /// Deliberately pointless arithmetic. Kept off the main thread and stopped
    /// the moment the state moves, so this costs battery for seconds, not
    /// minutes.
    private static func burn() {
        var x = 1.000001
        while !Thread.current.isCancelled {
            for _ in 0..<2_000_000 { x = (x * 1.0000001).squareRoot() + 1 }
            if x.isNaN { return }
        }
    }
}
