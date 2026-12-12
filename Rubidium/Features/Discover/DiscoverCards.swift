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
    /// One grey line saying what the rail is, as the App Store puts under its
    /// own ("Play the latest and greatest").
    var subtitle: String?
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .lockupLineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lockupLineLimit(1)
                }
            }
            // Inside the link, so the tap target is the whole header. 50pt for a
            // title alone and 67 with a subtitle, as the App Store's own: the
            // title sits 13pt down and the rows start straight after.
            .padding(.top, AppStoreMetrics.shelfHeaderTop)
            .padding(.bottom, AppStoreMetrics.shelfHeaderBottom)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppStoreMetrics.margin)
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
    @State private var signing: LibraryItem?

    private var app: AltApp { browseApp.app }
    private var version: AltAppVersion? { app.latestCompatibleVersion }

    private var activeJob: AppDownloader.Job? {
        downloader.job(forListing: app.name,
                       sourceName: browseApp.sourceName,
                       bundleIdentifier: app.bundleIdentifier)
    }

    /// This listing's build, once Get has put it in the Library.
    private var downloaded: LibraryItem? {
        library.downloadedOriginal(forListing: app.name,
                                   sourceName: browseApp.sourceName,
                                   bundleIdentifier: app.bundleIdentifier,
                                   version: version?.version)
    }

    var body: some View {
        content
            .sheet(item: $signing) { item in
                PrepareSignSheet(item: item)
            }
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
        } else if let downloaded {
            // The download already worked. Going back to Get looked like it
            // had failed silently; the next step is signing it.
            Button { signing = downloaded } label: {
                Text("Sign").fontWeight(.bold)
            }
            .getPillStyle(solidFill: solidFill, solidForeground: solidForeground)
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

    /// 374 x 329, the App Store's editorial card: art over a 66pt lockup bar.
    static let cardHeight: CGFloat = AppStoreMetrics.cardHeight
    static let barHeight: CGFloat = AppStoreMetrics.cardBarHeight
    static let artHeight: CGFloat = cardHeight - barHeight
    static let cornerRadius: CGFloat = AppStoreMetrics.cardRadius
    static let heroIcon: CGFloat = 132

    private var app: AltApp { browseApp.app }

    @State private var tint: Color
    /// The icon's colours for the iOS 18 mesh, nine of them, top-left first.
    @State private var meshColors: [Color]?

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
        // Colours already sampled are used from the first frame; the hashed
        // hue is only for an icon that has never been seen.
        _tint = State(initialValue: IconPalette.shared.cachedColor(for: iconURL)
                      ?? DiscoverTint.color(for: browseApp.app.bundleIdentifier,
                                            saturation: 0.62, brightness: 0.78))
        _meshColors = State(initialValue: IconPalette.shared.cachedMeshColors(for: iconURL))
    }

    /// The App Store's editorial card: art above, a lockup bar below, both in
    /// one rounded shape. The art is built from the icon alone - its own
    /// colours as a mesh, a blown-up blurred copy drifting slowly behind a crisp
    /// large one - so it needs no artwork the listing does not have.
    var body: some View {
        VStack(spacing: 0) {
            art
                .frame(height: Self.artHeight)
                // After the frame: the blown-up icon is taller than the art
                // area and would otherwise show through the bar under it.
                .clipped()
                .overlay(alignment: .topLeading) { headline }
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }

            bar
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.cardHeight)
        .background(tint.mixed(withBlack: 0.55))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
        )
        .modifier(IconTint(iconURL: iconURL,
                           fallbackKey: app.bundleIdentifier,
                           tint: $tint))
        // The card is fixed-size artwork that the rail pages on, so its text
        // stops growing at the largest standard size. Past that the headline
        // ran over the icon and the name was cut to a few letters. The app's
        // page, one tap away, has all of it at full size, and VoiceOver reads
        // the card whole.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: iconURL) {
            if let known = IconPalette.shared.cachedMeshColors(for: iconURL) {
                meshColors = known
                return
            }
            let colors = await IconPalette.shared.meshColors(for: iconURL)
            withAnimation(.easeInOut(duration: 0.25)) { meshColors = colors }
        }
        .onAppear { drifting = !reduceMotion }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drifting = false

    /// What is new about the listing, then what it says about itself.
    private var headline: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(eyebrow.uppercased())
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 1)
        .padding(AppStoreMetrics.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }

    /// Name, category and rating, and Get, on the card's own darker colour.
    private var bar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(detailLine)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onOpen() }

            Spacer(minLength: 8)
            // White on the card's own colour, as the App Store's editorial
            // cards do - the app's accent on its own tinted card read as a
            // disabled grey pill.
            AppGetButton(browseApp: browseApp,
                         solidFill: .white.opacity(0.22),
                         solidForeground: .white)
        }
        .padding(.horizontal, AppStoreMetrics.cardInset)
        .frame(height: Self.barHeight)
        .background(Color.black.opacity(0.4))
    }

    /// The category, and the rating where the App Store has one.
    private var detailLine: String {
        guard let rating else { return category }
        return "\(category) \u{00B7} \u{2605} \(String(format: "%.1f", rating))"
    }

    private var art: some View {
        ZStack {
            LinearGradient(colors: [tint, tint.mixed(withBlack: 0.35)],
                           startPoint: .top, endPoint: .bottom)
            if iconURL != nil {
                // The glow: the icon blown up past the card and blurred into a
                // wash, moving a few points either way so the card is never
                // quite still.
                RemoteImage(url: iconURL, contentMode: .fill) { Color.clear }
                    .scaleEffect(drifting ? 3.1 : 2.6)
                    .offset(x: drifting ? 24 : -24, y: drifting ? -10 : 14)
                    .blur(radius: 60)
                    .saturation(1.5)
                    .opacity(0.7)
                    .animation(reduceMotion ? nil
                               : .easeInOut(duration: 9).repeatForever(autoreverses: true),
                               value: drifting)
            }
            if #available(iOS 18.0, *), let meshColors, meshColors.count == 9 {
                MeshGradient(width: 3, height: 3,
                             points: [[0, 0], [0.5, 0], [1, 0],
                                      [0, 0.5], [0.58, 0.44], [1, 0.5],
                                      [0, 1], [0.5, 1], [1, 1]],
                             colors: meshColors,
                             smoothsColors: true)
                    .opacity(0.55)
            }
            // A scrim for the white text, strongest where the text is.
            LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.25)],
                           startPoint: .top, endPoint: .bottom)
            RemoteAppIconView(url: iconURL, size: Self.heroIcon)
                .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                .offset(y: 26)
        }
        .clipped()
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
        AdaptiveLockup(spacing: AppStoreMetrics.lockupIconGap) {
            RemoteAppIconView(url: iconURL, size: AppStoreMetrics.lockupIcon)
        } label: {
            VStack(alignment: .leading, spacing: AppStoreMetrics.lockupTitleToSubtitle) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lockupLineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lockupLineLimit(1)
                }
            }
            .padding(.vertical, 2)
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

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Get goes under the row at the accessibility sizes, for the same
        // reason the row itself stacks - see `AdaptiveLockup`.
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { entry }
            } else {
                HStack(spacing: 2) { entry }
            }
        }
        // One row is one app, so the Get on it is one of that app's own
        // actions - see `AppAccentModifier`.
        .appAccent(iconURL: iconURL)
    }

    @ViewBuilder private var entry: some View {
        RailAppRow(browseApp: browseApp,
                   title: title,
                   detail: detail,
                   iconURL: iconURL)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onOpen() }

        AppGetButton(browseApp: browseApp)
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
        "Kids": "figure.and.child.holdinghands",
        "Other": "square.grid.2x2.fill"
    ]

    static func name(for category: String) -> String {
        CompatibleSymbol.name(symbols[category] ?? "square.grid.2x2.fill")
    }
}

/// A category as a tile on the Search page: its name and glyph on a gradient
/// drawn from the glyph's own colour, as the App Store's Browse tiles are
/// coloured by category.
struct CategoryTile: View {

    let name: String
    let count: Int

    var body: some View {
        let tint = CategoryStyle.tint(for: name)
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            CategoryIcon(category: name, size: 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(10)
                .opacity(0.9)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(12)
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// How a category is drawn in a chip: one or two SF Symbols in the colours of
/// the App Store's own category glyph.
///
/// Read off the App Store's category chips on an iPhone running iOS 27, one
/// glyph at a time. Apple's are custom artwork, so these are the nearest SF
/// Symbols: the same subject, the same colours, drawn in palette rendering.
struct CategoryStyle {

    struct Part {
        let symbol: String
        let primary: Color
        let secondary: Color?

        init(_ symbol: String, _ primary: Color, _ secondary: Color? = nil) {
            self.symbol = symbol
            self.primary = primary
            self.secondary = secondary
        }
    }

    let parts: [Part]

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r / 255, green: g / 255, blue: b / 255)
    }

    private static let red     = rgb(235, 64, 82)
    private static let blue    = rgb(52, 128, 245)
    private static let sky     = rgb(76, 184, 246)
    private static let green   = rgb(104, 204, 52)
    private static let yellow  = rgb(250, 190, 40)
    private static let orange  = rgb(240, 130, 50)
    private static let tan     = rgb(205, 155, 96)
    private static let purple  = rgb(110, 76, 240)
    private static let gray    = rgb(158, 160, 166)
    private static let lime    = rgb(140, 214, 40)

    /// The order chips take until the user changes it.
    ///
    /// Not the App Store's, and not by size: it leads with what people come to
    /// a sideloading catalogue for - social, streaming, music, photo and video
    /// apps, and games - then the everyday utilities, then the long tail.
    static let defaultOrder: [String] = [
        "Social Networking", "Entertainment", "Music", "Photo & Video", "Games",
        "Productivity", "Utilities", "Health & Fitness", "Lifestyle", "Education",
        "Finance", "Shopping", "Travel", "Navigation", "News", "Sports",
        "Food & Drink", "Graphics & Design", "Business", "Developer Tools",
        "Books", "Reference", "Medical", "Weather", "Magazines & Newspapers", "Kids"
    ]

    private static let styles: [String: [Part]] = [
        "Books":                  [Part("books.vertical.fill", yellow, orange)],
        "Business":               [Part("briefcase.fill", tan, tan.opacity(0.7))],
        "Developer Tools":        [Part("wrench.and.screwdriver.fill", blue, sky)],
        "Education":              [Part("graduationcap.fill", gray, gray.opacity(0.7))],
        "Entertainment":          [Part("popcorn.fill", red, yellow)],
        "Finance":                [Part("creditcard.fill", green, gray)],
        "Food & Drink":           [Part("fork.knife", gray), Part("cup.and.saucer.fill", sky)],
        "Games":                  [Part("gamecontroller.fill", gray, gray.opacity(0.6))],
        "Graphics & Design":      [Part("paintpalette.fill", orange, yellow)],
        "Health & Fitness":       [Part("figure.run", green)],
        "Kids":                   [Part("balloon.2.fill", red, purple)],
        "Lifestyle":              [Part("chair.lounge.fill", red, tan)],
        "Magazines & Newspapers": [Part("magazine.fill", gray, gray.opacity(0.7))],
        "Medical":                [Part("stethoscope", purple)],
        "Music":                  [Part("music.quarternote.3", green, sky)],
        "Navigation":             [Part("location.north.circle.fill", .white, blue)],
        "News":                   [Part("newspaper.fill", gray, gray.opacity(0.7))],
        "Photo & Video":          [Part("camera.fill", gray, gray.opacity(0.7))],
        "Productivity":           [Part("paperplane.fill", blue)],
        "Reference":              [Part("quote.bubble.fill", gray, gray.opacity(0.7))],
        "Shopping":               [Part("bag.fill", green), Part("bag.fill", sky)],
        "Social Networking":      [Part("bubble.left.and.bubble.right.fill", red, sky)],
        "Sports":                 [Part("sportscourt.fill", lime, green)],
        "Travel":                 [Part("airplane", sky)],
        "Utilities":              [Part("calculator.fill", gray, gray.opacity(0.7))],
        "Weather":                [Part("cloud.sun.fill", sky, yellow)]
    ]

    /// The colour a category is known by: its glyph's main colour.
    ///
    /// A glyph colour that is white or grey would give a tile white text on a
    /// near-white ground, so those fall through to the glyph's other colour,
    /// and failing that to blue.
    static func tint(for category: String) -> Color {
        let parts = styles[category] ?? [Part("square.grid.2x2.fill", gray, blue)]
        for part in parts {
            for candidate in [part.primary, part.secondary].compactMap({ $0 }) where isStrong(candidate) {
                return candidate
            }
        }
        // Nothing in the glyph carries white text: a stable colour of the
        // category's own rather than the same blue on every such tile.
        return DiscoverTint.color(for: category, saturation: 0.6, brightness: 0.75)
    }

    /// Saturated enough, and dark enough, to carry white text.
    private static func isStrong(_ color: Color) -> Bool {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return saturation > 0.4 && brightness <= 0.97
    }

    static func style(for category: String) -> CategoryStyle {
        let parts = styles[category] ?? [Part("square.grid.2x2.fill", gray, blue)]
        // A symbol newer than the running iOS draws nothing; fall back to the
        // older generic name rather than leave a blank chip.
        return CategoryStyle(parts: parts.map { part in
            UIImage(systemName: part.symbol) == nil
                ? Part(CategorySymbol.name(for: category), part.primary, part.secondary)
                : part
        })
    }
}

/// A category's glyph, drawn the way the App Store draws its chip icons.
struct CategoryIcon: View {

    let category: String
    var size: CGFloat = 20
    /// A fixed column to left-align the glyphs in, for lists where several
    /// glyphs of different widths stack and the names beside them must line up.
    var columnWidth: CGFloat?

    var body: some View {
        let glyphs = HStack(spacing: -size * 0.12) {
            ForEach(Array(CategoryStyle.style(for: category).parts.enumerated()), id: \.offset) { _, part in
                Image(systemName: part.symbol)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(part.primary, part.secondary ?? part.primary)
                    .font(.system(size: size * (CategoryStyle.style(for: category).parts.count > 1 ? 0.8 : 1),
                                  weight: .semibold))
            }
        }
        if let columnWidth {
            glyphs.frame(width: columnWidth, height: size * 1.3, alignment: .leading)
        } else {
            glyphs.frame(minWidth: size * 1.3, minHeight: size * 1.3)
        }
    }
}
