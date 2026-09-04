//
//  FlappyArt.swift
//  Rubidium
//
//  The drawing half of Flappy Sign: palette, the bird's pixel map, and the
//  static scenery band.
//
//  Everything is drawn procedurally in world points rather than shipped as
//  image assets - partly so it scales to any screen without a pile of @2x
//  files, and partly because the sprites of the game this imitates are not
//  ours to bundle. The bird is a pixel map because a pixel bird drawn as
//  smooth ellipses stops looking like the thing immediately.
//
//  The scenery does not scroll. Neither does the original's: its background
//  is a fixed image and only the base strip moves, which is why the ground
//  reads as fast and the city as far away.
//

import SwiftUI

enum FlappyPalette {
    static let sky = Color(red: 0.31, green: 0.75, blue: 0.79)
    static let cloud = Color(red: 0.91, green: 0.98, blue: 0.94)
    static let cloudShade = Color(red: 0.82, green: 0.94, blue: 0.90)

    static let building = Color(red: 0.72, green: 0.89, blue: 0.87)
    static let buildingDark = Color(red: 0.63, green: 0.84, blue: 0.83)
    static let window = Color(red: 0.80, green: 0.93, blue: 0.91)

    static let bush = Color(red: 0.45, green: 0.79, blue: 0.29)
    static let bushDark = Color(red: 0.33, green: 0.63, blue: 0.21)

    static let pipeOutline = Color(red: 0.20, green: 0.31, blue: 0.11)
    static let pipeEdge = Color(red: 0.35, green: 0.60, blue: 0.18)
    static let pipeHighlight = Color(red: 0.76, green: 0.94, blue: 0.50)
    static let pipeMid = Color(red: 0.53, green: 0.80, blue: 0.28)
    static let pipeShadow = Color(red: 0.30, green: 0.50, blue: 0.14)

    static let grass = Color(red: 0.45, green: 0.79, blue: 0.29)
    static let grassStripe = Color(red: 0.33, green: 0.60, blue: 0.19)
    static let ground = Color(red: 0.87, green: 0.84, blue: 0.60)
    static let groundStripe = Color(red: 0.80, green: 0.76, blue: 0.47)
    static let groundLine = Color(red: 0.20, green: 0.31, blue: 0.11)

    /// Keys used by the bird's pixel map.
    static func birdColor(for key: Character) -> Color? {
        switch key {
        case "K": return Color(red: 0.15, green: 0.13, blue: 0.11)   // outline
        case "Y": return Color(red: 0.98, green: 0.73, blue: 0.24)   // body
        case "O": return Color(red: 0.90, green: 0.55, blue: 0.16)   // belly
        case "W": return .white                                       // wing and eye
        case "B": return Color(red: 0.15, green: 0.13, blue: 0.11)   // pupil
        case "R": return Color(red: 0.94, green: 0.42, blue: 0.20)   // beak
        default:  return nil                                          // "." transparent
        }
    }
}

/// The bird, one character per pixel.
///
/// 17x12 at two world points per pixel makes a 34x24 bird, which is the size
/// the original's is relative to a 288-wide playfield. The hit box in
/// `FlappyWorld` is deliberately smaller than this.
enum FlappyBirdSprite {

    static let pixelSize = 2.0

    static let rows = [
        "......KKKKK......",
        "....KKYYYYYKK....",
        "...KYYYYYYYYYKK..",
        "..KYYYYYYYYWWWKK.",
        "..KYYYYYYYYWBWKK.",
        ".KWWWWKYYYYWWWKKK",
        ".KWWWWWKYYYKRRRRK",
        ".KWWWWWKYYYRRRRK.",
        "..KWWWKYYYYRRRK..",
        "..KYYYYYYYYYYKK..",
        "...KOOOOOOOOKK...",
        "....KKKKKKKK.....",
    ]

    static var width: Double { Double(rows[0].count) * pixelSize }
    static var height: Double { Double(rows.count) * pixelSize }

    /// Draws the bird centred on the origin, so the caller can rotate around
    /// it before calling this.
    static func draw(in context: inout GraphicsContext) {
        let originX = -width / 2
        let originY = -height / 2

        for (row, line) in rows.enumerated() {
            for (column, key) in line.enumerated() {
                guard let color = FlappyPalette.birdColor(for: key) else { continue }
                let rect = CGRect(x: originX + Double(column) * pixelSize,
                                  y: originY + Double(row) * pixelSize,
                                  width: pixelSize, height: pixelSize)
                context.fill(Path(rect), with: .color(color))
            }
        }
    }
}

/// The city, the clouds and the hedge along the bottom of the sky.
///
/// Laid out from a seed so it is the same every time the screen appears -
/// scenery that reshuffles itself on every redraw is a strobe light.
enum FlappyScenery {

    static let bushHeight = 34.0
    static let skylineHeight = 46.0
    static let cloudHeight = 26.0

    static func draw(in context: inout GraphicsContext, width: Double, groundTop: Double) {
        // Stacked bottom-up: hedge on the ground, city standing behind it,
        // cloud bank along the city's rooftops.
        let bushTop = groundTop - bushHeight
        let skylineTop = bushTop - skylineHeight

        drawClouds(in: &context, width: width, baseline: skylineTop + 8)
        drawSkyline(in: &context, width: width, bottom: bushTop + 6)
        drawBushes(in: &context, width: width, bottom: groundTop)
    }

    /// A bank of stepped blocks sitting on a solid band, rather than curves -
    /// the silhouette has to stay square-edged like everything else here.
    private static func drawClouds(in context: inout GraphicsContext,
                                   width: Double, baseline: Double) {
        context.fill(Path(CGRect(x: 0, y: baseline, width: width, height: cloudHeight)),
                     with: .color(FlappyPalette.cloud))

        let unit = 9.0
        let profile = [1.0, 2.0, 3.0, 2.0, 1.0, 2.0]
        var x = -unit * 2
        var index = 0
        while x < width + unit * 2 {
            let blockHeight = profile[index % profile.count] * unit
            context.fill(Path(CGRect(x: x, y: baseline - blockHeight,
                                     width: unit + 0.5, height: blockHeight + 2)),
                         with: .color(FlappyPalette.cloud))
            x += unit
            index += 1
        }

        context.fill(Path(CGRect(x: 0, y: baseline + cloudHeight - 5,
                                 width: width, height: 5)),
                     with: .color(FlappyPalette.cloudShade))
    }

    private static func drawSkyline(in context: inout GraphicsContext,
                                    width: Double, bottom: Double) {
        // Deterministic heights, so the same city is there every time.
        let pattern = [0.55, 0.85, 0.40, 1.00, 0.62, 0.30, 0.78, 0.48, 0.92, 0.36]
        let blockWidth = 26.0
        var x = -10.0
        var index = 0

        while x < width {
            let height = skylineHeight * pattern[index % pattern.count]
            let rect = CGRect(x: x, y: bottom - height, width: blockWidth - 4, height: height)
            context.fill(Path(rect),
                         with: .color(index.isMultiple(of: 2)
                                      ? FlappyPalette.building
                                      : FlappyPalette.buildingDark))

            // Windows: two columns, as many rows as the building can hold.
            var windowY = rect.minY + 6
            while windowY + 4 < rect.maxY - 4 {
                for offset in [5.0, 13.0] {
                    context.fill(Path(CGRect(x: rect.minX + offset, y: windowY,
                                             width: 4, height: 4)),
                                 with: .color(FlappyPalette.window))
                }
                windowY += 9
            }

            x += blockWidth
            index += 1
        }
    }

    private static func drawBushes(in context: inout GraphicsContext,
                                   width: Double, bottom: Double) {
        let top = bottom - bushHeight
        context.fill(Path(CGRect(x: 0, y: top + 10, width: width, height: bushHeight - 10)),
                     with: .color(FlappyPalette.bush))

        // Rounded tops along the hedge, alternating size.
        let step = 22.0
        var x = -step / 2
        var index = 0
        while x < width + step {
            let size = index.isMultiple(of: 2) ? 22.0 : 16.0
            let rect = CGRect(x: x, y: top + 10 - size / 2, width: size, height: size)
            context.fill(Path(ellipseIn: rect), with: .color(FlappyPalette.bush))
            x += step
            index += 1
        }

        // A darker band low down, which is what stops the hedge reading as a
        // flat green rectangle.
        var shadowX = 0.0
        while shadowX < width {
            context.fill(Path(ellipseIn: CGRect(x: shadowX, y: bottom - 14,
                                                width: 26, height: 14)),
                         with: .color(FlappyPalette.bushDark))
            shadowX += 34
        }
    }
}
