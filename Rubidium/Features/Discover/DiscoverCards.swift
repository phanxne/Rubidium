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
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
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
                Spacer(minLength: 0)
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

    var body: some View {
        Text(title)
            .font(.title2.bold())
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
                Text("Get")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(solidFill == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(solidFill ?? Color(.quaternarySystemFill)))
            }
            .buttonStyle(.plain)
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
    /// The App Store's own artwork where one is known - see
    /// `AppCategoryStore.iconURL(for:)`. Not defaulted to `browseApp.app.iconURL`
    /// internally so the resolution logic lives in exactly one place.
    var iconURL: URL?
    var onOpen: () -> Void

    private var app: AltApp { browseApp.app }

    @State private var tint: Color

    init(browseApp: BrowseApp, title: String, category: String,
         iconURL: URL? = nil, onOpen: @escaping () -> Void) {
        self.browseApp = browseApp
        self.title = title
        self.category = category
        self.iconURL = iconURL
        self.onOpen = onOpen
        // A hash of the identifier, only until the artwork resolves: stable
        // and distinct, but with no relationship to the icon sitting on it.
        // `IconTint` below replaces it with a sample of the real thing.
        _tint = State(initialValue: DiscoverTint.color(for: browseApp.app.bundleIdentifier,
                                                       saturation: 0.62, brightness: 0.78))
    }

    /// The tap-to-open lives on the background-and-icon layer alone, not on
    /// the whole card. `AppGetButton` sits in the corner as a sibling overlay
    /// rather than sharing a container with a `.onTapGesture`, the same
    /// problem `RailAppEntry` exists to avoid below: a plain tap gesture on
    /// an ancestor still fires alongside a `Button` inside it; Get would have
    /// opened the detail page on every download.
    var body: some View {
        ZStack {
            cardBackground
        }
        .overlay(alignment: .top) {
            // Centred in the zone above the title, not the card's own
            // geometric middle - that put the icon equidistant from the top
            // edge and the title/Get row, when the title row already reads
            // as the card's natural bottom weight. 188 is the measured
            // distance from the card's top edge to the title's top edge at
            // the card's fixed 236pt height and this text stack - it isn't
            // derived, so it has to move if either does.
            Color.clear
                .frame(height: 188)
                .overlay(
                    RemoteAppIconView(url: iconURL, size: 88)
                        .overlay(
                            RoundedRectangle(cornerRadius: 19.6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                        )
                        .shadow(color: tint.darker.opacity(0.6), radius: 16, y: 8)
                )
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .overlay(alignment: .bottom) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(category)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // The same capsule the rail rows use, so Get reads as one
                // control across the feed. Only the label differs: red on a
                // dark row is the app's accent, but on a saturated card of
                // the app's own colour it is one hue too many.
                // White at low opacity, not the system fill: that fill is
                // near-black, and on a saturated card it reads as a hole
                // punched through the artwork rather than a control sitting
                // on it.
                AppGetButton(browseApp: browseApp,
                             solidFill: Color.white.opacity(0.22))
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 236)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .modifier(IconTint(iconURL: iconURL,
                           fallbackKey: app.bundleIdentifier,
                           tint: $tint))
    }

    private var cardBackground: some View {
        LinearGradient(colors: [tint, tint.darker],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private extension Color {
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
        HStack(spacing: 18) {
            RemoteAppIconView(url: iconURL, size: 56)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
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
