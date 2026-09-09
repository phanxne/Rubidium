//
//  GetProgressRing.swift
//  Rubidium
//
//  What a Get button turns into while its download is running.
//
//  The App Store's shape: the button is replaced by a ring that fills, with a
//  stop control at its centre, rather than a bar and a byte counter appearing
//  underneath it. Byte counts answer a question nobody asked - "how many
//  megabytes so far" is only ever a proxy for "how much longer", and on the
//  one screen with room for it that question is answered directly.
//

import SwiftUI

struct GetProgressRing: View {

    let fraction: Double
    /// Seconds left, where the transfer has run long enough to estimate one.
    /// Nil everywhere but the App Detail view, which is the only place with
    /// room for a second label beside the ring.
    var secondsRemaining: TimeInterval?
    let onStop: () -> Void

    var diameter: CGFloat = 31

    var body: some View {
        HStack(spacing: 8) {
            if let text = remainingText {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    // Digits that do not reflow as the estimate counts down.
                    .monospacedDigit()
            }

            Button(action: onStop) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.15), lineWidth: 2.3)
                    Circle()
                        .trim(from: 0, to: max(fraction, 0.02))
                        .stroke(AnyShapeStyle(.tint),
                                style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(AnyShapeStyle(.tint))
                        .frame(width: diameter * 0.28, height: diameter * 0.28)
                }
                .frame(width: diameter, height: diameter)
                .animation(.easeOut(duration: 0.25), value: fraction)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop download")
        }
    }

    private var remainingText: String? {
        guard let secondsRemaining, secondsRemaining.isFinite, secondsRemaining > 0 else {
            return nil
        }
        // Rounded up, and never "0 sec left": a download that says it is done
        // while it is still running reads as stuck.
        let seconds = Int(secondsRemaining.rounded(.up))
        if seconds < 60 { return "\(max(seconds, 1)) sec left" }
        let minutes = Int((secondsRemaining / 60).rounded(.up))
        if minutes < 60 { return "\(minutes) min left" }
        let hours = Int((secondsRemaining / 3600).rounded(.up))
        return "\(hours) hr left"
    }
}
