//
//  FlappySign.swift
//  Crucible
//
//  Ten gaps in a row before the sign starts.
//
//  The simulation is FlappyWorld; this file runs a clock at it, turns taps
//  into flaps, and draws the result. Dying costs the run, not the ritual -
//  the score resets to zero and the pipes come back exactly as hard as they
//  were, which is the whole joke.
//
//  There is no skip button, as advertised. There is Abandon, in the gate's
//  toolbar, which cancels the sign - every ritual has to have a way out, but
//  the way out is not a shortcut to signing.
//

import SwiftUI
import UIKit

// MARK: - Driver

/// Runs the clock at `FlappyWorld` and republishes it for SwiftUI.
///
/// The world is a struct on purpose; this is the only object, and it publishes
/// a frame counter rather than the world itself so a sixty-times-a-second
/// redraw does not also diff every pipe.
@MainActor
final class FlappyDriver: ObservableObject {

    @Published private(set) var frame = 0

    private(set) var world = FlappyWorld()
    private var timer: Timer?
    private var onEvents: (([FlappyWorld.Event]) -> Void)?

    func start(onEvents: @escaping ([FlappyWorld.Event]) -> Void) {
        guard timer == nil else { return }
        self.onEvents = onEvents
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func flap() {
        world.flap()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func step() {
        let events = world.step(1.0 / 60)
        frame &+= 1
        if !events.isEmpty { onEvents?(events) }
    }
}

// MARK: - Ritual

struct FlappyRitual: View {

    let onPass: () -> Void

    @StateObject private var driver = FlappyDriver()
    @State private var didPass = false

    private var world: FlappyWorld { driver.world }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                readout
                field
                footer
            }
        }
        .navigationTitle(RadioactiveFeature.flappySign.title)
        .onAppear { driver.start(onEvents: handle) }
        .onDisappear { driver.stop() }
    }

    // MARK: Readout

    private var readout: some View {
        VStack(spacing: 8) {
            HStack {
                Text(world.isClear ? "CLEAR" : "GATED")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(world.isClear ? .green : .yellow)
                Spacer()
                Text(verbatim: "\(world.score) / \(FlappyWorld.gapsToClear)")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.12))
                    Rectangle()
                        .fill(Color.yellow)
                        .frame(width: geo.size.width
                               * Double(world.score) / Double(FlappyWorld.gapsToClear))
                }
            }
            .frame(height: 6)
            .clipShape(Capsule())

            HStack {
                Text(verbatim: world.deaths == 0 ? "TEN GAPS, IN ONE RUN"
                                                 : "DIED \(world.deaths)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if world.best > 0 {
                    Text(verbatim: "BEST \(world.best)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.yellow.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    // MARK: Field

    private var field: some View {
        Canvas { context, size in
            // Reading `frame` is what ties the drawing to the clock.
            _ = driver.frame

            for pipe in world.pipes {
                let x = pipe.x * size.width
                let width = FlappyWorld.pipeHalfWidth * 2 * size.width
                let top = CGRect(x: x - width / 2, y: 0,
                                 width: width, height: pipe.gapTop * size.height)
                let bottom = CGRect(x: x - width / 2, y: pipe.gapBottom * size.height,
                                    width: width,
                                    height: (1 - pipe.gapBottom) * size.height)
                context.fill(Path(top), with: .color(.yellow.opacity(0.85)))
                context.fill(Path(bottom), with: .color(.yellow.opacity(0.85)))
            }

            let radius = FlappyWorld.birdRadius * size.width
            let bird = CGRect(x: FlappyWorld.birdX * size.width - radius,
                              y: world.birdY * size.height - radius,
                              width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: bird), with: .color(.white))
        }
        .overlay {
            if !world.hasStarted && !world.isClear {
                Text(world.deaths == 0 ? "TAP TO BEGIN" : "TAP TO TRY AGAIN")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .background(Color.white.opacity(0.04))
        .contentShape(Rectangle())
        .onTapGesture { driver.flap() }
    }

    // MARK: Footer

    private var footer: some View {
        Text("Tap to flap. Hitting anything puts you back to zero. The pipes are the "
           + "same every time; there is no skip.")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.white.opacity(0.45))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
    }

    // MARK: Events

    private func handle(_ events: [FlappyWorld.Event]) {
        for event in events {
            switch event {
            case .scored:
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            case .died:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            case .cleared:
                guard !didPass else { continue }
                didPass = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                driver.stop()
                onPass()
            }
        }
    }
}
