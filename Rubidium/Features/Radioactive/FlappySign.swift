//
//  FlappySign.swift
//  Rubidium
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

        FlappyScenery.draw(in: &context, width: width, groundTop: sky)
        for pipe in world.pipes { draw(pipe, in: &context, skyHeight: sky) }
        drawGround(in: &context, width: width, top: sky, height: height - sky)
        // The score is hidden until a run is under way: it sits where the
        // "tap to begin" prompt does, and the two on top of each other is
        // unreadable.
        if world.phase != .waiting { drawScore(in: &context, width: width) }
        drawBird(in: &context)
    }

    /// A pipe is a shaded column plus a wider lid at the mouth, both outlined.
    /// The shading is a hard-stopped gradient rather than a smooth one - a
    /// bright highlight a third of the way in, flat colour either side of it -
    /// which is what the drawn-on-a-grid original looks like.
    private func draw(_ pipe: FlappyWorld.Pipe,
                      in context: inout GraphicsContext,
                      skyHeight: Double) {
        let lidHeight = 26.0
        let lidOverhang = 5.0

        func shade(_ rect: CGRect) {
            let gradient = Gradient(stops: [
                .init(color: FlappyPalette.pipeEdge, location: 0.00),
                .init(color: FlappyPalette.pipeEdge, location: 0.10),
                .init(color: FlappyPalette.pipeHighlight, location: 0.14),
                .init(color: FlappyPalette.pipeHighlight, location: 0.34),
                .init(color: FlappyPalette.pipeMid, location: 0.38),
                .init(color: FlappyPalette.pipeMid, location: 0.74),
                .init(color: FlappyPalette.pipeShadow, location: 0.78),
                .init(color: FlappyPalette.pipeShadow, location: 1.00),
            ])
            context.fill(Path(rect),
                         with: .linearGradient(gradient,
                                               startPoint: CGPoint(x: rect.minX, y: rect.midY),
                                               endPoint: CGPoint(x: rect.maxX, y: rect.midY)))
            context.stroke(Path(rect), with: .color(FlappyPalette.pipeOutline), lineWidth: 2)
        }

        let topColumnHeight = max(0, pipe.gapTop - lidHeight)
        let bottomLidTop = pipe.gapBottom
        let bottomColumnTop = bottomLidTop + lidHeight

        // Columns first, then lids over them, so the outline between a lid
        // and its column does not show through.
        shade(CGRect(x: pipe.x, y: -2,
                     width: FlappyWorld.pipeWidth, height: topColumnHeight + 2))
        shade(CGRect(x: pipe.x, y: bottomColumnTop,
                     width: FlappyWorld.pipeWidth,
                     height: max(0, skyHeight - bottomColumnTop + 2)))
        shade(CGRect(x: pipe.x - lidOverhang, y: max(-2, pipe.gapTop - lidHeight),
                     width: FlappyWorld.pipeWidth + lidOverhang * 2,
                     height: min(lidHeight, pipe.gapTop + 2)))
        shade(CGRect(x: pipe.x - lidOverhang, y: bottomLidTop,
                     width: FlappyWorld.pipeWidth + lidOverhang * 2,
                     height: lidHeight))
    }

    /// The base: a green hazard strip with diagonal stripes over a tan floor.
    /// This is the only layer that scrolls, which is what makes the city look
    /// far away and the ground look fast.
    private func drawGround(in context: inout GraphicsContext,
                            width: Double, top: Double, height: Double) {
        let grassHeight = 16.0
        let offset = world.groundOffset.truncatingRemainder(dividingBy: 24)

        context.fill(Path(CGRect(x: 0, y: top, width: width, height: height)),
                     with: .color(FlappyPalette.ground))
        context.fill(Path(CGRect(x: 0, y: top, width: width, height: grassHeight)),
                     with: .color(FlappyPalette.grass))

        // Diagonal stripes, clipped to the grass strip.
        context.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: 0, y: top, width: width, height: grassHeight)))
            var x = -offset - grassHeight
            while x < width + grassHeight {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: top + grassHeight))
                stripe.addLine(to: CGPoint(x: x + grassHeight, y: top))
                stripe.addLine(to: CGPoint(x: x + grassHeight + 10, y: top))
                stripe.addLine(to: CGPoint(x: x + 10, y: top + grassHeight))
                stripe.closeSubpath()
                layer.fill(stripe, with: .color(FlappyPalette.grassStripe))
                x += 24
            }
        }

        // Hard lines top and bottom of the grass strip.
        context.fill(Path(CGRect(x: 0, y: top - 2, width: width, height: 2)),
                     with: .color(FlappyPalette.groundLine))
        context.fill(Path(CGRect(x: 0, y: top + grassHeight, width: width, height: 2)),
                     with: .color(FlappyPalette.groundLine))

        // Tan below. Narrow dashes just under the grass rather than full-height
        // bands: the floor should read as texture, not as a picket fence.
        var tanX = -offset
        while tanX < width {
            context.fill(Path(CGRect(x: tanX, y: top + grassHeight + 2,
                                     width: 10, height: 6)),
                         with: .color(FlappyPalette.groundStripe))
            tanX += 24
        }
    }

    private func drawScore(in context: inout GraphicsContext, width: Double) {
        let label = Text(verbatim: "\(world.score)")
            .font(.system(size: 40, weight: .black, design: .rounded))
        var outline = context.resolve(label)
        outline.shading = .color(FlappyPalette.pipeOutline)
        var face = context.resolve(label)
        face.shading = .color(.white)

        let size = face.measure(in: CGSize(width: width, height: 120))
        let centre = CGPoint(x: width / 2, y: 54 + size.height / 2)

        // A black outline in the shape of the digits, drawn as four offset
        // copies. The original's numerals are outlined, and white-on-sky
        // without it is nearly invisible.
        for dx in [-2.0, 2.0] {
            for dy in [-2.0, 2.0] {
                context.draw(outline, at: CGPoint(x: centre.x + dx, y: centre.y + dy))
            }
        }
        context.draw(face, at: centre)
    }

    private func drawBird(in context: inout GraphicsContext) {
        // A waiting bird bobs, as it does in the original. Purely cosmetic,
        // so it lives here rather than in the simulation.
        let bob = world.phase == .waiting
            ? sin(Double(driver.frame) / 9) * 5
            : 0

        context.drawLayer { layer in
            layer.translateBy(x: FlappyWorld.birdX, y: world.birdY + bob)
            layer.rotate(by: world.tilt)
            FlappyBirdSprite.draw(in: &layer)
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
