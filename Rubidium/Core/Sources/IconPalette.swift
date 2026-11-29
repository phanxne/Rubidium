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
    private var meshCache: [URL: [Color]] = [:]

    private init() {}

    /// Everything already sampled, readable without awaiting the actor, so a
    /// card that comes back on screen is drawn in its colours straight away
    /// instead of in the fallback hue and then faded across. Written only
    /// from the actor, read from anywhere, guarded by a lock.
    private final class Settled: @unchecked Sendable {
        private let lock = NSLock()
        private var colors: [URL: Color] = [:]
        private var meshes: [URL: [Color]] = [:]

        func color(_ url: URL) -> Color? { lock.withLock { colors[url] } }
        func mesh(_ url: URL) -> [Color]? { lock.withLock { meshes[url] } }
        func set(_ color: Color, for url: URL) { lock.withLock { colors[url] = color } }
        func set(_ mesh: [Color], for url: URL) { lock.withLock { meshes[url] = mesh } }
    }

    private nonisolated let settled = Settled()

    nonisolated func cachedColor(for url: URL?) -> Color? {
        url.flatMap { settled.color($0) }
    }

    nonisolated func cachedMeshColors(for url: URL?) -> [Color]? {
        url.flatMap { settled.mesh($0) }
    }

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
        if let result {
            cache[url] = result
            settled.set(result, for: url)
        }
        return result
    }

    /// The colour the icon is mostly made of, not the most colourful pixel in it.
    ///
    /// Scoring pixels by saturation and keeping the single best one - which is
    /// what this used to do - answers "what is the most vivid thing anywhere in
    /// this artwork", and that is a different question. Finch's icon is a grey
    /// bird on a pale ground with a small yellow beak; forty-two of two hundred
    /// and fifty-six pixels carried any real colour, one of them scored a
    /// perfect 1.0, and the card came out canary yellow behind a grey app.
    ///
    /// So area decides instead. Saturated pixels are binned by hue, adjacent
    /// bins are counted together so a single colour split across a bin boundary
    /// still wins, and the winning band has to cover a fifth of the icon before
    /// it is allowed to speak for it. Below that the icon is not really a
    /// coloured icon and its average is the honest answer - grey for Finch,
    /// near-black for Threads, off-white for Notion.
    /// Nine colours for a 3x3 mesh gradient: the average of each ninth of the
    /// icon, row by row from the top-left, saturation lifted a little so the
    /// mesh reads as colour rather than as a blur of it.
    func meshColors(for url: URL?) async -> [Color]? {
        guard let url else { return nil }
        if let cached = meshCache[url] { return cached }
        guard let image = await ImageCache.shared.image(for: url),
              let colors = Self.gridColors(of: image) else { return nil }
        meshCache[url] = colors
        settled.set(colors, for: url)
        return colors
    }

    private static func gridColors(of image: UIImage) -> [Color]? {
        let side = 12, cell = 4
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cgImage = image.cgImage
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var cells: [(Double, Double, Double)] = []
        for row in 0..<3 {
            for column in 0..<3 {
                var r = 0.0, g = 0.0, b = 0.0, n = 0.0
                for y in (row * cell)..<((row + 1) * cell) {
                    for x in (column * cell)..<((column + 1) * cell) {
                        let index = (y * side + x) * 4
                        let alpha = Double(pixels[index + 3]) / 255
                        guard alpha > 0.5 else { continue }
                        r += Double(pixels[index]) / 255 / alpha
                        g += Double(pixels[index + 1]) / 255 / alpha
                        b += Double(pixels[index + 2]) / 255 / alpha
                        n += 1
                    }
                }
                guard n > 0 else { return nil }
                cells.append((r / n, g / n, b / n))
            }
        }

        // The centre ninth is usually the glyph - a black ladder, a white
        // logo - and as a mesh colour it put a dark or bright blot right
        // behind the icon. It takes the blend of the eight around it instead.
        let ring = cells.enumerated().filter { $0.offset != 4 }.map(\.element)
        cells[4] = (ring.map(\.0).reduce(0, +) / 8,
                    ring.map(\.1).reduce(0, +) / 8,
                    ring.map(\.2).reduce(0, +) / 8)

        return cells.map { cell in
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, a: CGFloat = 0
            UIColor(red: cell.0, green: cell.1, blue: cell.2, alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &a)
            // Lifted off black and held under white, so no cell reads as a
            // hole or a flare in the mesh.
            return Color(hue: Double(hue),
                         saturation: min(Double(saturation) * 1.2, 1),
                         brightness: min(max(Double(brightness), 0.35), 0.92))
        }
    }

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

        let bucketCount = 24
        var counts = [Int](repeating: 0, count: bucketCount)
        var sums = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: bucketCount)
        var total = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)

        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.5 else { continue } // transparent corners say nothing

            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            total = (total.r + r, total.g + g, total.b + b, total.n + 1)

            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC <= 0 ? 0 : (maxC - minC) / maxC
            // Washed-out, near-black and near-white pixels have unreliable hue,
            // so they contribute to the average but never to a hue band.
            guard saturation >= 0.25, maxC >= 0.15, maxC <= 0.97 else { continue }

            let bucket = Int(hue(r: r, g: g, b: b) * Double(bucketCount)) % bucketCount
            counts[bucket] += 1
            sums[bucket] = (sums[bucket].r + r, sums[bucket].g + g, sums[bucket].b + b)
        }

        guard total.n > 0 else { return nil }

        var bestBucket = 0
        var bestWeight = -1
        for bucket in 0..<bucketCount {
            let neighbours = [(bucket + bucketCount - 1) % bucketCount, bucket, (bucket + 1) % bucketCount]
            let weight = neighbours.reduce(0) { $0 + counts[$1] }
            if weight > bestWeight {
                bestWeight = weight
                bestBucket = bucket
            }
        }

        if Double(bestWeight) / total.n >= 0.20 {
            let neighbours = [(bestBucket + bucketCount - 1) % bucketCount,
                              bestBucket,
                              (bestBucket + 1) % bucketCount]
            let count = Double(neighbours.reduce(0) { $0 + counts[$1] })
            let r = neighbours.reduce(0.0) { $0 + sums[$1].r } / count
            let g = neighbours.reduce(0.0) { $0 + sums[$1].g } / count
            let b = neighbours.reduce(0.0) { $0 + sums[$1].b } / count
            return usable(r: r, g: g, b: b)
        }

        return usable(r: total.r / total.n, g: total.g / total.n, b: total.b / total.n)
    }

    /// Keeps a sampled colour inside the band a card gradient can actually be
    /// read on: dark enough not to blow out under white text, light enough not
    /// to look like a hole in the feed, and never fully saturated.
    private static func usable(r: Double, g: Double, b: Double) -> Color {
        let maxC = max(r, g, b), minC = min(r, g, b)
        let value = min(max(maxC, 0.30), 0.82)
        let saturation = min(maxC <= 0 ? 0 : (maxC - minC) / maxC, 0.85)
        return Color(hue: hue(r: r, g: g, b: b),
                     saturation: saturation,
                     brightness: value)
    }

    /// Hue in 0..<1, the same convention `Color(hue:saturation:brightness:)` takes.
    private static func hue(r: Double, g: Double, b: Double) -> Double {
        let maxC = max(r, g, b), minC = min(r, g, b)
        let delta = maxC - minC
        guard delta > 0 else { return 0 }
        let raw: Double
        switch maxC {
        case r: raw = (g - b) / delta
        case g: raw = 2 + (b - r) / delta
        default: raw = 4 + (r - g) / delta
        }
        let degrees = raw * 60
        return (degrees < 0 ? degrees + 360 : degrees) / 360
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
            // Already sampled: set it without the fade, which is for colour
            // arriving, not for colour that was here all along.
            if let known = IconPalette.shared.cachedColor(for: iconURL) {
                tint = known
                return
            }
            if let sampled = await IconPalette.shared.color(for: iconURL) {
                withAnimation(.easeInOut(duration: 0.25)) { tint = sampled }
            }
        }
    }
}
