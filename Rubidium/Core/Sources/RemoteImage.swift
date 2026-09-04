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

    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 300
        // Icons and screenshots are small; cap by cost so a few large
        // screenshots cannot evict every icon.
        memory.totalCostLimit = 64 * 1024 * 1024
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

    private func load(url: URL, key: String) async -> UIImage? {
        let fileURL = Paths.imageCache.appendingPathComponent(key)

        if let data = try? Data(contentsOf: fileURL), let image = UIImage(data: data) {
            memory.setObject(image, forKey: key as NSString, cost: data.count)
            return image
        }

        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let image = UIImage(data: data) else { return nil }

        try? data.write(to: fileURL, options: .atomic)
        memory.setObject(image, forKey: key as NSString, cost: data.count)
        return image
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
    @State private var isLoading = false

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
        guard let url, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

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
