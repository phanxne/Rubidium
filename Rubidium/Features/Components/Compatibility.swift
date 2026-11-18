//
//  Compatibility.swift
//  Rubidium
//
//  Backfills for the handful of iOS 16 APIs the app used before it dropped to
//  an iOS 15 deployment target. Each one keeps the iOS 16 behaviour where it
//  exists and degrades to the nearest honest equivalent below it.
//

import SwiftUI
import UIKit

// MARK: - Share

/// `ShareLink` in toolbar-button form.
///
/// `ShareLink` is iOS 16. The share sheet itself is not - it is
/// `UIActivityViewController`, which has been there since iOS 6 - so the only
/// thing missing below 16 is the SwiftUI wrapper around it.
struct ShareButton: View {

    let item: String
    @State private var presenting = false

    var body: some View {
        Button {
            presenting = true
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("Share")
        .sheet(isPresented: $presenting) {
            ActivityView(items: [item])
        }
    }
}

private struct ActivityView: UIViewControllerRepresentable {

    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Sheet sizing

extension View {

    /// Half-height sheet on iOS 16 and up, full sheet below.
    ///
    /// `presentationDetents` is iOS 16 with no iOS 15 equivalent that is worth
    /// building - the pre-16 alternative is a custom presentation controller,
    /// and a full-height sheet is a mild regression rather than a broken one.
    @ViewBuilder
    func mediumDetent() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.medium])
        } else {
            self
        }
    }

    /// A sheet that opens half-height and can be dragged to near-full.
    ///
    /// Sheet chrome - the grabber and the rounded corners - stays at every
    /// size; this is never a true full-screen presentation. Below iOS 16 there
    /// are no detents at all and the sheet is already full height, which is
    /// the larger of the two sizes rather than a broken one.
    @ViewBuilder
    func expandableDetents() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                // Otherwise a drag on a list inside the sheet resizes the
                // sheet instead of scrolling the list, and a list taller than
                // the medium detent cannot be reached at all without first
                // pulling the sheet to full height.
                .presentationContentInteraction(.scrolls)
        } else if #available(iOS 16.0, *) {
            self.presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    /// The system's prominent button: Liquid Glass on iOS 26, a filled capsule
    /// before it.
    ///
    /// A system style rather than a hand-drawn capsule so the press state,
    /// the disabled look, Dynamic Type, Increase Contrast and the tint all
    /// come from the OS. `borderedProminent` is iOS 15, so this has no
    /// fallback problem.
    @ViewBuilder
    func prominentCapsuleButton() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
                .controlSize(.large)
        } else {
            self.buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        }
    }

    /// The App Store's Get pill: a light grey capsule holding bold, upper-case
    /// accent text. Drawn as the App Store draws it - no glass, no border - so
    /// it reads the same beside Apple's own rows. With a `solidFill` (a card
    /// with colour of its own) the capsule takes that fill and white text.
    func getPillStyle(solidFill: Color? = nil, solidForeground: Color? = nil) -> some View {
        buttonStyle(AppStoreGetStyle(fill: solidFill, foreground: solidForeground))
    }

    /// The system search field, at the bottom on iOS 26 and under the
    /// navigation bar before it.
    ///
    /// iOS 26 puts search at the bottom of the screen on iPhone, as Settings
    /// does. Earlier releases only have it in the navigation bar, and `.always`
    /// keeps it from collapsing away inside a half-height sheet.
    ///
    /// Left alone, an active search hides the navigation bar's title and
    /// buttons, which on a pushed list takes the back button with it. From
    /// iOS 17.1 that can be turned off, and it is: a list somebody is searching
    /// is still a list they may want to leave.
    @ViewBuilder
    func systemSearch(text: Binding<String>) -> some View {
        if #available(iOS 26.0, *) {
            self.searchable(text: text, prompt: "Search")
                .searchPresentationToolbarBehavior(.avoidHidingContent)
                .toolbar { DefaultToolbarItem(kind: .search, placement: .bottomBar) }
        } else if #available(iOS 17.1, *) {
            self.searchable(text: text,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search")
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            self.searchable(text: text,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search")
        }
    }

    /// Hides a `List`'s system background so a custom one shows through.
    ///
    /// `scrollContentBackground` is iOS 16. Below it the same effect comes from
    /// `UITableView`'s appearance proxy, which is global - so this sets it while
    /// the view is on screen and puts it back on the way out.
    @ViewBuilder
    func clearListBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self.onAppear { UITableView.appearance().backgroundColor = .clear }
                .onDisappear { UITableView.appearance().backgroundColor = nil }
        }
    }

    /// Letter spacing, where the platform has it.
    ///
    /// `kerning` is iOS 16. There is no iOS 15 view modifier for it, so below
    /// 16 the text simply renders at its natural spacing - a typographic
    /// nicety lost, nothing more.
    @ViewBuilder
    func letterSpacing(_ amount: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            self.kerning(amount)
        } else {
            self
        }
    }

    /// A scope bar under the search field, where the platform has one.
    ///
    /// `searchScopes` is iOS 16. Below it the field simply searches
    /// everything, which is what the widest scope does anyway - the bar
    /// narrows results, it does not unlock any.
    @ViewBuilder
    func compatSearchScopes<S>(_ scope: Binding<S>,
                               options: [S],
                               label: @escaping (S) -> String) -> some View
    where S: Hashable & Identifiable {
        if #available(iOS 16.0, *) {
            self.searchScopes(scope) {
                ForEach(options) { option in
                    Text(label(option)).tag(option)
                }
            }
        } else {
            self
        }
    }

    /// A floating Liquid Glass pill.
    ///
    /// The capsule shape is the system's own for a floating control, so this
    /// takes `.capsule` rather than a hand-picked radius. `interactive` is for
    /// pills the user touches - it makes the glass react to the press - and is
    /// off for purely decorative ones.
    @ViewBuilder
    func glassPill(interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular,
                             in: .capsule)
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
        }
    }

    /// Hides a list row's separator.
    ///
    /// `listRowSeparator` is iOS 15, so this is only a wrapper for symmetry
    /// with the rest of this file - it needs no fallback.
    func hiddenRowSeparator() -> some View {
        listRowSeparator(.hidden)
    }

    /// Hides a scroll view's own scrollbar.
    ///
    /// `scrollIndicators` is iOS 16. Below it the indicator stays - it is a
    /// two-point hairline that fades on its own, so leaving it is a cosmetic
    /// difference rather than a broken one, and the alternative is reaching
    /// into `UIScrollView`'s global appearance proxy for every scroll view in
    /// the app.
    @ViewBuilder
    func hiddenScrollIndicators() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollIndicators(.hidden)
        } else {
            self
        }
    }

    /// Liquid Glass where the platform has it, a material where it does not.
    ///
    /// `glassEffect` is iOS 26. Below it `.ultraThinMaterial` is the closest
    /// honest equivalent - it blurs and tints what is behind it, it just does
    /// not refract or react to motion.
    @ViewBuilder
    func glassBackground(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular,
                             in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

/// See `View.getPillStyle`.
struct AppStoreGetStyle: ButtonStyle {

    var fill: Color?
    /// Text colour on a solid fill; white when not given.
    var foreground: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Measured off the App Store on iOS 27: title-case, 17pt
            // semibold, a 74 x 32pt capsule.
            .font(.body.weight(.semibold))
            .foregroundStyle(fill == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(foreground ?? Color.white))
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(minWidth: 74, minHeight: 32)
            .background(Capsule().fill(fill ?? Color(.tertiarySystemFill)))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}
