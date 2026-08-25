//
//  FlappySign.swift
//  Crucible
//
//  Ten gaps in a row before the sign starts.
//
//  The simulation is FlappyWorld, in the original's 288-wide point units;
//  this file scales that to the screen, turns taps into flaps, and draws it.
//  Everything is drawn in world points inside a single scaled Canvas, so the
//  bird, the pipes and the ground all keep their proportions to each other on
//  any screen - which is most of what makes it feel like the game rather than
//  like a rectangle avoiding other rectangles.
//
//  Dying costs the run, not the ritual: the score resets to zero and the
//  pipes come back exactly as hard as they were.
//
//  There is no skip button, as advertised. There is Abandon, in the gate's
//  toolbar, which cancels the sign - every ritual has to have a way out, but
//  the way out is not a shortcut to signing.
//

import SwiftUI
import UIKit

// MARK: - Palette

private enum FlappyPalette {
    static let sky = Color(red: 0.31, green: 0.75, blue: 0.79)
    static let pipe = Color(red: 0.45, green: 0.75, blue: 0.18)
    static let pipeLight = Color(red: 0.60, green: 0.87, blue: 0.32)
    static let pipeDark = Color(red: 0.33, green: 0.50, blue: 0.13)
    static let ground = Color(red: 0.87, green: 0.85, blue: 0.58)
    static let groundDark = Color(red: 0.77, green: 0.74, blue: 0.44)
    static let grass = Color(red: 0.45, green: 0.75, blue: 0.18)
    static let body = Color(red: 0.97, green: 0.82, blue: 0.19)
    static let bodyDark = Color(red: 0.87, green: 0.65, blue: 0.13)
    static let beak = Color(red: 0.95, green: 0.53, blue: 0.15)
}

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

    func layout(visibleHeight: Double, spawnEdge: Double) {
        world.layout(visibleHeight: visibleHeight, spawnEdge: spawnEdge)
    }

    func flap() {
        if let event = world.flap() { onEvents?([event]) }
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
        VStack(spacing: 0) {
            readout
            field
            footer
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(RadioactiveFeature.flappySign.title)
        .onAppear { driver.start(onEvents: handle) }
        .onDisappear { driver.stop() }
    }

    // MARK: Readout

    private var readout: some View {
        HStack {
            Text(world.isClear ? "CLEAR" : "GATED")
                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                .foregroundStyle(world.isClear ? .green : .yellow)
            Spacer()
            if world.best > 0 {
                Text(verbatim: "BEST \(world.best)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            }
            if world.deaths > 0 {
                Text(verbatim: "DIED \(world.deaths)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Text(verbatim: "\(world.score) / \(FlappyWorld.gapsToClear)")
                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: Field

    private var field: some View {
        GeometryReader { geo in
            // One scale for both axes, taken off the width, so the playfield
            // keeps the original's proportions and the extra height a phone
            // has over 288x512 becomes extra sky.
            let scale = geo.size.width / FlappyWorld.worldWidth
            let visibleHeight = geo.size.height / scale

            Canvas { context, size in
                // Reading `frame` is what ties the drawing to the clock.
                _ = driver.frame

                context.scaleBy(x: scale, y: scale)
                draw(in: &context, width: size.width / scale, height: visibleHeight)
            }
            .background(FlappyPalette.sky)
            .contentShape(Rectangle())
            .onTapGesture { driver.flap() }
            .onAppear {
                driver.layout(visibleHeight: visibleHeight,
                              spawnEdge: geo.size.width / scale)
            }
            .onChange(of: geo.size) { _ in
                driver.layout(visibleHeight: visibleHeight,
                              spawnEdge: geo.size.width / scale)
            }
            .overlay { prompt }
        }
    }

    @ViewBuilder private var prompt: some View {
        if world.phase == .waiting && !world.isClear {
            Text(world.deaths == 0 ? "TAP TO BEGIN" : "TAP TO TRY AGAIN")
                .font(.system(size: 15, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 0, x: 2, y: 2)
                .padding(.top, 90)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, width: Double, height: Double) {
        let sky = world.skyHeight

        for pipe in world.pipes { draw(pipe, in: &context, skyHeight: sky) }

        drawGround(in: &context, width: width, top: sky, height: height - sky)
        // The score is hidden until a run is under way: it sits where the
        // "tap to begin" prompt does, and the two on top of each other is
        // unreadable.
        if world.phase != .waiting { drawScore(in: &context, width: width) }
        drawBird(in: &context)
    }

    /// A pipe is a column plus a wider lid at the mouth, which is the shape
    /// that reads as a pipe rather than as a bar.
    private func draw(_ pipe: FlappyWorld.Pipe,
                      in context: inout GraphicsContext,
                      skyHeight: Double) {
        let lidHeight = 26.0
        let lidOverhang = 4.0

        func column(_ rect: CGRect) {
            context.fill(Path(rect), with: .color(FlappyPalette.pipe))
            // A light stripe down the left and a dark one down the right is
            // the whole of the original's shading.
            context.fill(Path(CGRect(x: rect.minX + 4, y: rect.minY,
                                     width: 6, height: rect.height)),
                         with: .color(FlappyPalette.pipeLight))
            context.fill(Path(CGRect(x: rect.maxX - 8, y: rect.minY,
                                     width: 8, height: rect.height)),
                         with: .color(FlappyPalette.pipeDark))
        }

        let top = CGRect(x: pipe.x, y: 0,
                         width: FlappyWorld.pipeWidth,
                         height: max(0, pipe.gapTop - lidHeight))
        let topLid = CGRect(x: pipe.x - lidOverhang, y: max(0, pipe.gapTop - lidHeight),
                            width: FlappyWorld.pipeWidth + lidOverhang * 2,
                            height: min(lidHeight, pipe.gapTop))
        let bottomLid = CGRect(x: pipe.x - lidOverhang, y: pipe.gapBottom,
                               width: FlappyWorld.pipeWidth + lidOverhang * 2,
                               height: lidHeight)
        let bottom = CGRect(x: pipe.x, y: pipe.gapBottom + lidHeight,
                            width: FlappyWorld.pipeWidth,
                            height: max(0, skyHeight - pipe.gapBottom - lidHeight))

        column(top)
        column(bottom)
        column(topLid)
        column(bottomLid)
        for lid in [topLid, bottomLid] {
            context.stroke(Path(lid), with: .color(FlappyPalette.pipeDark), lineWidth: 2)
        }
    }

    /// Scrolls with the pipes, because a static floor under moving pipes is
    /// the first thing that gives a clone away.
    private func drawGround(in context: inout GraphicsContext,
                            width: Double, top: Double, height: Double) {
        context.fill(Path(CGRect(x: 0, y: top, width: width, height: height)),
                     with: .color(FlappyPalette.ground))
        context.fill(Path(CGRect(x: 0, y: top, width: width, height: 8)),
                     with: .color(FlappyPalette.grass))

        let stripe = 24.0
        let offset = world.groundOffset.truncatingRemainder(dividingBy: stripe * 2)
        var x = -offset
        while x < width {
            context.fill(Path(CGRect(x: x, y: top + 8, width: stripe, height: height - 8)),
                         with: .color(FlappyPalette.groundDark))
            x += stripe * 2
        }
    }

    private func drawScore(in context: inout GraphicsContext, width: Double) {
        var text = context.resolve(
            Text(verbatim: "\(world.score)")
                .font(.system(size: 44, weight: .black, design: .rounded)))
        text.shading = .color(.white)
        let size = text.measure(in: CGSize(width: width, height: 100))
        context.draw(text, at: CGPoint(x: width / 2, y: 60 + size.height / 2))
    }

    private func drawBird(in context: inout GraphicsContext) {
        let x = FlappyWorld.birdX
        // A waiting bird bobs, as it does in the original. Purely cosmetic,
        // so it lives here rather than in the simulation.
        let bob = world.phase == .waiting
            ? sin(Double(driver.frame) / 9) * 5
            : 0
        let y = world.birdY + bob

        context.drawLayer { layer in
            layer.translateBy(x: x, y: y)
            layer.rotate(by: world.tilt)

            let body = CGRect(x: -FlappyWorld.birdHalfWidth, y: -FlappyWorld.birdHalfHeight,
                              width: FlappyWorld.birdHalfWidth * 2,
                              height: FlappyWorld.birdHalfHeight * 2)
            layer.fill(Path(ellipseIn: body), with: .color(FlappyPalette.body))
            layer.fill(Path(ellipseIn: body.insetBy(dx: 3, dy: 3).offsetBy(dx: -1, dy: 3)),
                       with: .color(FlappyPalette.bodyDark))

            // Beak.
            layer.fill(Path(CGRect(x: FlappyWorld.birdHalfWidth - 4, y: -2,
                                   width: 8, height: 5)),
                       with: .color(FlappyPalette.beak))
            // Eye.
            layer.fill(Path(ellipseIn: CGRect(x: 3, y: -7, width: 7, height: 7)),
                       with: .color(.white))
            layer.fill(Path(ellipseIn: CGRect(x: 6, y: -5, width: 3, height: 3)),
                       with: .color(.black))
            // Wing, held high or low depending on which way the bird is going.
            let wingY = world.velocity < 0 ? -6.0 : 1.0
            layer.fill(Path(ellipseIn: CGRect(x: -10, y: wingY, width: 11, height: 6)),
                       with: .color(FlappyPalette.bodyDark))
        }
    }

    // MARK: Footer

    private var footer: some View {
        Text("Tap to flap. Hitting anything puts you back to zero. The pipes are the "
           + "same every time; there is no skip.")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.white.opacity(0.45))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
    }

    // MARK: Events

    private func handle(_ events: [FlappyWorld.Event]) {
        for event in events {
            switch event {
            case .flapped:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .scored:
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            case .died:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            case .ready:
                break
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
