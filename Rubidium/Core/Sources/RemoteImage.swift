//
//  RemoteImage.swift
//  Rubidium
//
//  Async image loading with a two-tier cache.
//
//  AsyncImage alone re-downloads on every appearance, which makes scrolling a
//  repository with a few hundred icons unpleasant and wasteful. This adds a
//  memory cache for the session and a disk cache that survives relaunches.
//

import CryptoKit
import SwiftUI

// MARK: - Cache

actor ImageCache {

    static let shared = ImageCache()

    /// NSCache is thread-safe, which is what lets a view read it synchronously
    /// while it builds - see `cachedImage(for:)`.
    private nonisolated(unsafe) let memory = NSCache<NSString, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 300
        // Icons and screenshots are small; cap by cost so a few large
        // screenshots cannot evict every icon.
        memory.totalCostLimit = 64 * 1024 * 1024
    }

    /// The image if it is already decoded in memory, without waiting.
    ///
    /// A view that reads this as it is created draws the icon in its first
    /// frame. Going through `image(for:)` instead always drew the placeholder
    /// first and the icon a hop later, so every row that scrolled back into
    /// view, and every page opened, re-"loaded" icons it already had.
    nonisolated func cachedImage(for url: URL) -> UIImage? {
        memory.object(forKey: Self.cacheKey(for: url) as NSString)
    }

    func image(for url: URL) async -> UIImage? {
        let key = Self.cacheKey(for: url)

        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }

        // Coalesce concurrent requests for the same URL - a grid of rows will
        // ask for the same icon many times at once.
        if let existing = inFlight[url] {
            return await existing.value
        }

        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.load(url: url, key: key)
        }
        inFlight[url] = task

        let result = await task.value
        inFlight[url] = nil
        return result
    }

    /// Nonisolated so disk reads and decodes for different icons run side by
    /// side. Isolated to the actor, a screen of icons read and decoded one
    /// after another.
    private nonisolated func load(url: URL, key: String) async -> UIImage? {
        let fileURL = Paths.imageCache.appendingPathComponent(key)

        if let data = try? Data(contentsOf: fileURL), let image = Self.decoded(data) {
            memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(of: image))
            return image
        }

        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let image = Self.decoded(data) else { return nil }

        try? data.write(to: fileURL, options: .atomic)
        memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(of: image))
        return image
    }

    /// Decoded here, off the main thread. `UIImage(data:)` alone defers the
    /// decode to the first time the image is drawn, which is on the main
    /// thread in the middle of a scroll.
    private nonisolated static func decoded(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    /// Decoded bitmap size, which is what the cache actually holds. The
    /// encoded byte count is often 10-50x smaller and left the byte limit
    /// unable to bound memory.
    private static func decodedCost(of image: UIImage) -> Int {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        return Int(min(pixels * 4, Double(Int.max / 2)))
    }

    func clearDisk() {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: Paths.imageCache, includingPropertiesForKeys: nil) else { return }
        for entry in entries { try? FileManager.default.removeItem(at: entry) }
        memory.removeAllObjects()
    }

    nonisolated static func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - View

struct RemoteImage<Placeholder: View>: View {

    let url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL?, contentMode: ContentMode = .fill,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.contentMode = contentMode
        self.placeholder = placeholder
        // Already in memory: draw it in the first frame, no placeholder.
        _image = State(initialValue: url.flatMap { ImageCache.shared.cachedImage(for: $0) })
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            // .task(id:) only restarts when url actually changes, so this
            // can't fire redundantly for an unchanged url - but url changing
            // on an existing view (e.g. a reused row after a refresh) must
            // still replace whatever icon is already showing, not skip past
            // it because `image` happens to be non-nil from the old url.
            if url == nil { image = nil }
            await load()
        }
    }

    private func load() async {
        // No in-flight guard: `.task(id: url)` already gives exactly one load
        // per url and cancels the previous one. A Bool guard made the new
        // task bail while the cancelled old load was still suspended in the
        // cache, so the new url's image never loaded.
        guard let url else { return }

        // In memory: swap it in now, with no fade - it is not arriving, it
        // was already here. This is also the path for a reused view whose
        // url changed.
        if let cached = ImageCache.shared.cachedImage(for: url) {
            if image !== cached { image = cached }
            return
        }

        let loaded = await ImageCache.shared.image(for: url)
        if !Task.isCancelled {
            withAnimation(.easeIn(duration: 0.15)) { image = loaded }
        }
    }
}

// MARK: - App icon

/// Rounded-rect app icon with a neutral placeholder.
struct RemoteAppIconView: View {

    let url: URL?
    var size: CGFloat = 60

    var body: some View {
        RemoteImage(url: url) {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
                .overlay(
                    Image(systemName: "app.dashed")
                        .font(.system(size: size * 0.4))
                        .foregroundStyle(.tertiary)
                )
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}
