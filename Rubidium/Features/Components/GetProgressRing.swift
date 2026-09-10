//
//  GetProgressRing.swift
//  Rubidium
//
//  What a Get button turns into while its download is running.
//
//  The App Store's shape, measured off it rather than approximated: a filled
//  disc the height of the pill it replaces, a faint full-circle track, the
//  progress drawn over that track from twelve o'clock, and a small stop glyph
//  in the middle. Apple draws a pause there because an App Store download can
//  be paused; ours stops, so it is a square.
//
//  Nothing else appears beside it. Byte counts and time estimates were both
//  tried here and both are noise at this size - the ring already says how far
//  along it is, and the only other thing the user might want is to stop, which
//  is the control itself.
//

import SwiftUI

struct GetProgressRing: View {

    let fraction: Double
    let onStop: () -> Void

    /// Matches the 32pt Get pill it stands in for on the detail page. The
    /// rails pass a smaller one.
    var diameter: CGFloat = 30

    private var lineWidth: CGFloat { max(diameter * 0.075, 2) }

    var body: some View {
        Button(action: onStop) {
            ZStack {
                Circle()
                    .fill(Color(.tertiarySystemFill))

                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: lineWidth)
                    .padding(lineWidth / 2)

                Circle()
                    // Never a bare zero: a ring with nothing drawn on it looks
                    // like a control that has not started rather than a
                    // download in its first second.
                    .trim(from: 0, to: max(min(fraction, 1), 0.03))
                    .stroke(AnyShapeStyle(.tint),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .padding(lineWidth / 2)
                    .rotationEffect(.degrees(-90))

                RoundedRectangle(cornerRadius: diameter * 0.05, style: .continuous)
                    .fill(AnyShapeStyle(.tint))
                    .frame(width: diameter * 0.3, height: diameter * 0.3)
            }
            .frame(width: diameter, height: diameter)
            .animation(.easeOut(duration: 0.25), value: fraction)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop download")
    }
}
