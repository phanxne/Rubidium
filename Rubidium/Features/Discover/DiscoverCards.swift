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

/// A section title whose chevron is the link, as the App Store draws it on
/// iOS 27: the title and a secondary chevron right after it, the pair being
/// the tap target. No rule above it and no trailing "See All".
struct DiscoverSectionHeader<Destination: View>: View {

    let title: String
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }
}

/// The same header without a destination, for sections that have no more to
/// show than what is already on screen.
struct DiscoverPlainHeader: View {

    let title: String

    var body: some View {
        Text(title)
            .font(.title2.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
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

/// The Get pill, and the choice it opens.
///
/// Get does not download the listing under the user's finger. A row in Discover
/// stands for a bundle identifier, and a bundle identifier is dozens of
/// separately-curated mods across several repositories - downloading whichever
/// one happened to sort first would be picking for the user without telling
/// them. So this opens `ModPickerSheet` seeded with the row's own listing, and
/// downloads what comes back.
///
/// The exception is an app with exactly one build anywhere, where there is
/// nothing to choose and a sheet would be a pointless step.
///
/// Shared by the search row and the rail row so a download behaves the same
/// wherever it starts - in particular so both scope "already downloaded" to
/// this exact listing rather than to its bundle identifier.
struct AppGetButton: View {

    let browseApp: BrowseApp
    /// Solid fill for the Get pill, white text on top, instead of the default
    /// system-fill capsule with tinted text. For cards that sit on their own
    /// colour already - a grey pill floating on a coloured card reads as
    /// disabled next to it.
    var solidFill: Color?
    var solidForeground: Color? = nil

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloader: AppDownloader
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var preferences: Preferences

    @State private var errorMessage: String?
    @State private var isPicking = false

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forListing: app.name,
                       sourceName: browseApp.sourceName,
                       bundleIdentifier: app.bundleIdentifier)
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
            .sheet(isPresented: $isPicking) {
                ModPickerSheet(bundleIdentifier: app.bundleIdentifier,
                               preferred: browseApp) { listing, chosen in
                    download(app: listing.app, version: chosen, sourceName: listing.sourceName)
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let job = activeJob, job.state == .downloading {
            GetProgressRing(fraction: job.fraction) {
                downloader.cancel(job)
            }
        } else if version != nil {
            Button { beginGet() } label: {
                Text("Get").fontWeight(.bold)
            }
            .getPillStyle(solidFill: solidFill, solidForeground: solidForeground)
        }
    }

    private func beginGet() {
        // Dumb Mode takes the row at face value: this row is one listing, so
        // Get downloads that listing and nothing is chosen on the way.
        guard !preferences.isDumbMode else {
            download()
            return
        }

        let builds = sources.builds(forBundleIdentifier: app.bundleIdentifier)
        let total = builds.reduce(0) { $0 + max($1.app.versions.count, 1) }
        if total > 1 {
            isPicking = true
        } else {
            download()
        }
    }

    private func download() {
        guard let version else { return }
        download(app: app, version: version, sourceName: browseApp.sourceName)
    }

    private func download(app: AltApp, version: AltAppVersion, sourceName: String) {
        Task { @MainActor in
            let state = await downloader.download(app: app,
                                                  version: version,
                                                  sourceName: sourceName,
                                                  into: library)
            // A cancellation says nothing the user does not already know -
            // they stopped it themselves a second ago - and the button has
            // already gone back to Get.
            if case .failed(let message) = state {
                errorMessage = message
            }
        }
    }
}

// MARK: - Featured

/// The wide card at the top of the feed: icon centred on a plain gradient,
/// name and category anchored to the bottom-left corner like a caption, Get
/// answering it from the bottom-right. The developer's name is dropped
/// entirely - the rail already spends its width on one app, and "who made
/// it" is AppDetailView's job, not a card meant to be read in half a second
/// while swiping past it.
struct FeaturedAppCard: View {

    let browseApp: BrowseApp
    /// The App Store's name for this app where one is known - see
    /// `AppCategoryStore.displayName(for:)`.
    var title: String
    var category: String
    /// A small label above the title: what is new about the listing.
    var eyebrow: String
    var subtitle: String?
    /// The App Store's rating, where the app has one.
    var rating: Double?
    var ratingCount: Int?
    /// See `AppCategoryStore.iconURL(for:)`.
    var iconURL: URL?
    var onOpen: () -> Void

    static let height: CGFloat = 280

    private var app: AltApp { browseApp.app }

    @State private var tint: Color

    init(browseApp: BrowseApp, title: String, category: String,
         eyebrow: String, subtitle: String?,
         rating: Double? = nil, ratingCount: Int? = nil,
         iconURL: URL? = nil, onOpen: @escaping () -> Void) {
        self.browseApp = browseApp
        self.title = title
        self.category = category
        self.eyebrow = eyebrow
        self.subtitle = subtitle
        self.rating = rating
        self.ratingCount = ratingCount
        self.iconURL = iconURL
        self.onOpen = onOpen
        _tint = State(initialValue: DiscoverTint.color(for: browseApp.app.bundleIdentifier,
                                                       saturation: 0.62, brightness: 0.78))
    }

    /// One self-contained card: the words on the leading side, the icon large
    /// and tilted, bleeding off the trailing edge, on a gradient made from the
    /// icon's own colour. The background is pulled toward black so white text
    /// reads on any icon, a lime one included. The tap-to-open covers the card;
    /// Get is a sibling, so the two never share a gesture - see `RailAppEntry`.
    var body: some View {
        ZStack(alignment: .topLeading) {
            background
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

            VStack(alignment: .leading, spacing: 0) {
                // The words keep to the leading side; the icon owns the
                // trailing one.
                VStack(alignment: .leading, spacing: 0) {
                    Text(eyebrow)
                        .font(.caption.weight(.bold))
                        .textCase(.uppercase)
                        .foregroundStyle(tint.lighter)
                        .padding(.bottom, 6)

                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2)
                            .padding(.top, 4)
                    }
                }
                .padding(.trailing, 110)
                .allowsHitTesting(false)

                Spacer(minLength: 12)

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let rating {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                Text(String(format: "%.1f", rating))
                                    .font(.footnote.weight(.bold))
                                if let ratingCount, ratingCount > 0 {
                                    Text("· \(AppDetailView.formattedCount(ratingCount)) Ratings")
                                        .font(.footnote)
                                        .foregroundStyle(.white.opacity(0.7))
                                }
                            }
                            .foregroundStyle(.white)
                        }
                        Label(category, systemImage: CategorySymbol.name(for: category))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    Spacer(minLength: 8)
                    // Solid white with the card's own colour for the word, the
                    // way a pill reads on a coloured surface on Apple's pages.
                    AppGetButton(browseApp: browseApp,
                                 solidFill: .white,
                                 solidForeground: tint.mixed(withBlack: 0.45))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .environment(\.colorScheme, .dark)
        .modifier(IconTint(iconURL: iconURL,
                           fallbackKey: app.bundleIdentifier,
                           tint: $tint))
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: [tint.mixed(withBlack: 0.15), tint.mixed(withBlack: 0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // A soft light from the top-left corner gives the flat colour depth.
            RadialGradient(colors: [.white.opacity(0.18), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 260)
            // A glow of the icon's colour behind it lifts it off the card.
            Circle()
                .fill(tint.lighter.opacity(0.55))
                .frame(width: 200, height: 200)
                .blur(radius: 50)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 50, y: -18)
            RemoteAppIconView(url: iconURL, size: 150)
                .rotationEffect(.degrees(-12))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 36, y: -18)
        }
    }
}

private extension Color {
    func mixed(withBlack amount: Double) -> Color { self.opacity(1).blended(withWhite: -amount) }
    var lighter: Color { self.opacity(1).blended(withWhite: 0.35) }
    var darker: Color { self.opacity(1).blended(withWhite: -0.35) }

    /// Mixes toward white (positive) or black (negative) in RGB space -
    /// `Color` has no HSB adjustment API of its own that survives dynamic
    /// (asset-catalog or environment-derived) colours, so this works on the
    /// resolved components instead of fighting that.
    private func blended(withWhite amount: Double) -> Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let target: CGFloat = amount >= 0 ? 1 : 0
        let t = CGFloat(abs(amount))
        return Color(red: Double(r + (target - r) * t),
                    green: Double(g + (target - g) * t),
                    blue: Double(b + (target - b) * t),
                    opacity: Double(a))
    }
}

// MARK: - Rail

/// One row inside a paged rail. Three of these stack vertically per column,
/// which is how the App Store fits nine apps into one swipe.
///
/// Deliberately without its Get button. The row is the link to the app's page
/// and Get opens a sheet, and a `Button` nested inside a `NavigationLink`'s
/// label makes the two fight over the same tap: SwiftUI resolves it by giving
/// the inner button everything and the link nothing, which is why tapping a
/// rail row used to do nothing at all. `RailAppEntry` places them side by side
/// instead, so each owns its own hit area.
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
            RemoteAppIconView(url: iconURL, size: 64)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)

            Spacer(minLength: 2)
        }
        .contentShape(Rectangle())
    }
}

/// A rail row and its Get button, as peers.
///
/// Two things had to change for a rail row to be usable at all.
///
/// The `ZStack { NavigationLink { EmptyView() }.opacity(0); row }` trick this
/// replaces only works inside a `List`, which gives the hidden link the row's
/// frame. Outside one it has no size, so nothing was tappable.
///
/// And the row cannot be a `NavigationLink` either, even a correctly sized one.
/// `PagedRail` pages on a `DragGesture`, and a link or button inside a view
/// whose ancestor carries a gesture wins the arbitration outright - a two
/// hundred point swipe across a card opened the app instead of turning the
/// page. A `TapGesture` loses to a drag the moment the finger travels, which is
/// exactly the behaviour wanted, so the row reports taps and the rail's owner
/// does the navigating.
struct RailAppEntry: View {

    let browseApp: BrowseApp
    var title: String
    var detail: String?
    var iconURL: URL?
    var onOpen: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            RailAppRow(browseApp: browseApp,
                       title: title,
                       detail: detail,
                       iconURL: iconURL)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

            AppGetButton(browseApp: browseApp)
        }
        // One row is one app, so the Get on it is one of that app's own
        // actions - see `AppAccentModifier`.
        .appAccent(iconURL: iconURL)
    }
}

// MARK: - Category tile

/// Opens one category. Colour is derived from the name so a category keeps the
/// same tile colour between launches without a hand-maintained table; the
/// symbol is mapped explicitly, because a hashed glyph would be nonsense.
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

/// The App Store's category chips carry colour glyphs, not tinted symbols.
/// These are the matching emoji, which render with the same depth and colour.
enum CategoryGlyph {

    private static let glyphs: [String: String] = [
        "Books": "📚", "Business": "💼", "Developer Tools": "🛠️",
        "Education": "🎓", "Entertainment": "🍿", "Finance": "💰",
        "Food & Drink": "🍔", "Games": "🎮", "Graphics & Design": "🎨",
        "Health & Fitness": "🏃", "Kids": "🧸", "Lifestyle": "🪑",
        "Magazines & Newspapers": "📰", "Medical": "🩺", "Music": "🎶",
        "Navigation": "🧭", "News": "🗞️", "Photo & Video": "📷",
        "Productivity": "📝", "Reference": "📖", "Shopping": "🛍️",
        "Social Networking": "💬", "Sports": "⚽️", "Travel": "✈️",
        "Utilities": "🧰", "Weather": "⛅️", "Stickers": "😀",
        "Tweaked": "🪄"
    ]

    static func glyph(for category: String) -> String {
        glyphs[category] ?? "🗂️"
    }
}
