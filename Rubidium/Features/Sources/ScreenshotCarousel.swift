//
//  ScreenshotCarousel.swift
//  Rubidium
//

import SwiftUI

struct ScreenshotCarousel: View {

    let screenshots: [Screenshot]
    /// The App Store's product-page shots on a 414pt iPhone: about 242pt wide
    /// for a modern portrait screenshot, with a 22pt continuous corner.
    var height: CGFloat = 520
    var cornerRadius: CGFloat = 22

    @State private var selected: Screenshot?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(screenshots) { screenshot in
                    Button {
                        selected = screenshot
                    } label: {
                        RemoteImage(url: screenshot.url, contentMode: .fit) {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(Color.secondary.opacity(0.12))
                                .frame(width: width(for: screenshot))
                        }
                        .frame(height: height)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
        .fullScreenCover(item: $selected) { screenshot in
            ScreenshotViewer(screenshots: screenshots, initial: screenshot)
        }
    }

    /// Uses the declared aspect ratio when the source provides one, otherwise
    /// assumes a modern portrait iPhone - the shape AltStore's shorthand implies.
    private func width(for screenshot: Screenshot) -> CGFloat {
        let ratio = screenshot.aspectRatio ?? (9.0 / 19.5)
        return height * ratio
    }
}

// MARK: - Full screen

private struct ScreenshotViewer: View {

    let screenshots: [Screenshot]
    let initial: Screenshot

    @Environment(\.dismiss) private var dismiss
    @State private var selection: String = ""

    var body: some View {
        NavStack {
            TabView(selection: $selection) {
                ForEach(screenshots) { screenshot in
                    RemoteImage(url: screenshot.url, contentMode: .fit) {
                        ProgressView()
                    }
                    .tag(screenshot.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .background(Color.black.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { selection = initial.id }
    }
}
