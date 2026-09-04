//
//  DiscoverCards.swift
//  Rubidium
//
//  The pieces the Discover feed is assembled from: a wide featured card, the
//  compact row that fills a paged rail, and the tile that opens a category.
//  All of them push AppDetailView, so a card is a link with art rather than a
//  control of its own - except the rail row, which carries its own Get button
//  so a browse pass never has to open a page to start a download.
//

import SwiftUI

// MARK: - Section header

/// A section title whose chevron is the link.
///
/// The App Store puts a trailing "See All" on the same line; this puts a
/// chevron immediately after the title instead, so the target of the tap is
/// the thing it is named after rather than a separate control at the far edge
/// of the screen.
struct DiscoverSectionHeader<Destination: View>: View {

    let title: String
    var subtitle: String?
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            VStack(alignment: .leading, spacing: 2) {
                if let subtitle {
                    Text(subtitle.uppercased())
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text(title)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        // Optically aligned: the glyph's own bounding box sits
                        // high against a bold title's baseline.
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }
}

/// The same header without a destination, for sections that have no more to
/// show than what is already on screen.
struct DiscoverPlainHeader: View {

    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let subtitle {
                Text(subtitle.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.title2.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }
}

// MARK: - Tint

/// A stable colour derived from a string, for anything with no artwork to
/// sample - category tiles, and hero cards whose icon has not loaded yet.
enum DiscoverTint {
    static func color(for key: String,
                      saturation: Double = 0.55,
                      brightness: Double = 0.72) -> Color {
        let hash = key.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        return Color(hue: Double(hash % 360) / 360,
                     saturation: saturation,
                     brightness: brightness)
    }
}

// MARK: - Get button

/// The Get pill, and the download it starts.
///
/// Shared by the browse row and the rail row so a download behaves the same
/// wherever it is triggered - in particular so both scope "already downloaded"
/// to this exact listing rather than to its bundle identifier, which dozens of
/// unrelated mods share.
struct AppGetButton: View {

    let browseApp: BrowseApp
    var compact = false

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader

    @State private var errorMessage: String?

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forListing: app.name,
                       sourceName: browseApp.sourceName,
                       bundleIdentifier: app.bundleIdentifier)
    }

    private var isDownloaded: Bool {
        !library.unsignedOriginals(forListing: app.name,
                                   sourceName: browseApp.sourceName,
                                   bundleIdentifier: app.bundleIdentifier).isEmpty
    }

    var body: some View {
        content
            .alert("Download failed",
                   isPresented: Binding(get: { errorMessage != nil },
                                        set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if let job = activeJob, job.state == .downloading {
            ProgressView(value: job.fraction)
                .frame(width: 30)
        } else if let job = activeJob, case .failed = job.state {
            Button { download() } label: {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title3)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
        } else if isDownloaded {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
        } else if version != nil {
            Button { download() } label: {
                Text("GET")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, compact ? 13 : 16)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(.tertiarySystemFill)))
            }
            .buttonStyle(.plain)
        }
    }

    private func download() {
        guard let version else { return }
        Task { @MainActor in
            let state = await downloader.download(app: app,
                                                  version: version,
                                                  sourceName: browseApp.sourceName,
                                                  into: library)
            if case .failed(let message) = state {
                errorMessage = message
            }
        }
    }
}

// MARK: - Featured

/// The wide card at the top of the feed. Deliberately art-led: a large icon
/// over a soft gradient, the way the App Store's story cards lead with an
/// image rather than a row.
///
/// The gradient is sampled from the icon itself, so the card always belongs to
/// the app sitting on it. Keying it to the bundle identifier instead - which
/// is what this used to do - produced stable, distinct, and completely
/// unrelated colours: a lime-green icon on a navy card.
struct FeaturedAppCard: View {

    let browseApp: BrowseApp
    /// The App Store's name for this app where one is known - see
    /// `AppCategoryStore.displayName(for:)`.
    var title: String
    var subtitle: String?
    var caption: String
    /// The App Store's own artwork where one is known - see
    /// `AppCategoryStore.iconURL(for:)`. Not defaulted to `browseApp.app.iconURL`
    /// internally so the resolution logic lives in exactly one place.
    var iconURL: URL?

    private var app: AltApp { browseApp.app }

    @State private var tint: Color

    init(browseApp: BrowseApp, title: String, subtitle: String? = nil,
         caption: String, iconURL: URL? = nil) {
        self.browseApp = browseApp
        self.title = title
        self.subtitle = subtitle
        self.caption = caption
        self.iconURL = iconURL
        _tint = State(initialValue: DiscoverTint.color(for: browseApp.app.bundleIdentifier,
                                                       saturation: 0.62, brightness: 0.78))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(colors: [tint.opacity(0.85), tint.opacity(0.35)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)

                RemoteAppIconView(url: iconURL, size: 96)
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
            }
            .frame(height: 168)

            VStack(alignment: .leading, spacing: 3) {
                Text(caption.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .frame(width: 280)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
        .modifier(IconTint(iconURL: iconURL,
                           fallbackKey: app.bundleIdentifier,
                           tint: $tint))
    }
}

// MARK: - Rail

/// One row inside a paged rail. Three of these stack vertically per column,
/// which is how the App Store fits nine apps into one swipe.
struct RailAppRow: View {

    let browseApp: BrowseApp
    var title: String
    /// The line under the name: a chart position, a category, whatever the
    /// section is actually about.
    var detail: String?
    /// See `FeaturedAppCard.iconURL`.
    var iconURL: URL?

    var body: some View {
        HStack(spacing: 12) {
            RemoteAppIconView(url: iconURL, size: 56)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            AppGetButton(browseApp: browseApp, compact: true)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Category tile

/// Opens one category. Colour is derived from the name so a category keeps the
/// same tile colour between launches without a hand-maintained table; the
/// symbol is mapped explicitly, because a hashed glyph would be nonsense.
struct CategoryTile: View {

    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: CategorySymbol.name(for: name))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text("\(count) app\(count == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.85))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 64)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [DiscoverTint.color(for: name),
                                    DiscoverTint.color(for: name).opacity(0.6)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Maps a category name to a symbol.
///
/// Covers both vocabularies deliberately: Apple's own genre names, which
/// arrive from the iTunes lookup, and `AppCategorizer`'s keyword buckets,
/// which are what an unresolved app falls back to. The two overlap but are not
/// the same list, and a tile with no symbol looked broken next to ones that
/// had them.
enum CategorySymbol {

    private static let symbols: [String: String] = [
        "Games": "gamecontroller.fill",
        "Photo & Video": "camera.fill",
        "Music": "music.note",
        "Social Networking": "bubble.left.and.bubble.right.fill",
        "Health & Fitness": "heart.fill",
        "Finance": "creditcard.fill",
        "Navigation": "map.fill",
        "Productivity": "checklist",
        "Education": "graduationcap.fill",
        "Shopping": "bag.fill",
        "Travel": "airplane",
        "News": "newspaper.fill",
        "Sports": "sportscourt.fill",
        "Entertainment": "play.tv.fill",
        "Utilities": "wrench.and.screwdriver.fill",
        "Tweaked": "wand.and.stars",
        "Lifestyle": "sparkles",
        "Weather": "cloud.sun.fill",
        "Business": "briefcase.fill",
        "Graphics & Design": "paintbrush.pointed.fill",
        "Food & Drink": "fork.knife",
        "Medical": "cross.case.fill",
        "Reference": "books.vertical.fill",
        "Books": "book.fill",
        "Developer Tools": "hammer.fill",
        "Magazines & Newspapers": "newspaper.fill",
        "Stickers": "face.smiling.fill",
        "Kids": "figure.and.child.holdinghands",
        "Other": "square.grid.2x2.fill"
    ]

    static func name(for category: String) -> String {
        symbols[category] ?? "square.grid.2x2.fill"
    }
}
