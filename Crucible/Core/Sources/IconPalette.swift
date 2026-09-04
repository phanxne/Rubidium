//
//  IconPalette.swift
//  Rubidium
//
//  The dominant colour of an app icon, for the card that sits behind it.
//
//  Hero cards previously took their tint from a hash of the bundle identifier,
//  which is stable and distinct but has no relationship to the artwork sitting
//  on top of it - a lime-green icon would land on a navy card. Sampling the
//  icon instead means the card always belongs to the app it is showing.
//

import SwiftUI
import UIKit

/// Extracts and caches one representative colour per icon URL.
actor IconPalette {

    static let shared = IconPalette()

    private var cache: [URL: Color] = [:]
    private var inFlight: [URL: Task<Color?, Never>] = [:]

    private init() {}

    /// The icon's dominant colour, or nil when there is no icon to sample.
    ///
    /// Coalesced per URL the same way `ImageCache` coalesces downloads: a feed
    /// of hero cards asks for the same artwork from several places at once.
    func color(for url: URL?) async -> Color? {
        guard let url else { return nil }
        if let cached = cache[url] { return cached }
        if let existing = inFlight[url] { return await existing.value }

        let task = Task<Color?, Never> {
            guard let image = await ImageCache.shared.image(for: url) else { return nil }
            return Self.dominantColor(of: image)
        }
        inFlight[url] = task

        let result = await task.value
        inFlight[url] = nil
        if let result { cache[url] = result }
        return result
    }

    /// Picks the most colourful pixel of a downscaled copy rather than the
    /// average of all of them.
    ///
    /// Averaging is the obvious approach and the wrong one: most icons are
    /// mostly background, and mixing a saturated mark into a large flat field
    /// returns a muddy grey that looks like a bug. Scoring by saturation, with
    /// brightness kept in a usable band, finds the colour a person would name
    /// if asked what colour the icon is.
    private static func dominantColor(of image: UIImage) -> Color? {
        let side = 16
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: side * side * 4)

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels,
                                      width: side, height: side,
                                      bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cgImage = image.cgImage
        else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var best: (score: Double, r: Double, g: Double, b: Double)?
        var sum = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)

        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.5 else { continue } // transparent corners say nothing

            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255

            sum = (sum.r + r, sum.g + g, sum.b + b, sum.n + 1)

            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC <= 0 ? 0 : (maxC - minC) / maxC
            // Near-black and near-white pixels have unreliable hue and make
            // washed-out or muddy cards, so they lose to anything with colour.
            let brightnessPenalty = maxC < 0.15 || maxC > 0.97 ? 0.25 : 1.0
            let score = saturation * brightnessPenalty

            if score > (best?.score ?? -1) {
                best = (score, r, g, b)
            }
        }

        // A genuinely monochrome icon has no colourful pixel to find; its
        // average is the honest answer there.
        if let best, best.score > 0.18 {
            return Color(.sRGB, red: best.r, green: best.g, blue: best.b, opacity: 1)
        }
        guard sum.n > 0 else { return nil }
        return Color(.sRGB,
                     red: sum.r / sum.n,
                     green: sum.g / sum.n,
                     blue: sum.b / sum.n,
                     opacity: 1)
    }
}

/// Loads an icon's dominant colour into a view, falling back to a stable
/// name-derived hue until (or unless) the artwork resolves.
struct IconTint: ViewModifier {
    let iconURL: URL?
    let fallbackKey: String
    @Binding var tint: Color

    func body(content: Content) -> some View {
        content.task(id: iconURL) {
            if let sampled = await IconPalette.shared.color(for: iconURL) {
                withAnimation(.easeInOut(duration: 0.25)) { tint = sampled }
            }
        }
    }
}
