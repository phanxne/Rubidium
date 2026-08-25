//
//  MorseRitual.swift
//  Crucible
//
//  Tap the file's name out in Morse before it will be signed.
//
//  The expected pattern for the current character is printed on screen. That
//  is not mercy for its own sake - without it the ritual is a memory test
//  about Morse rather than a tapping test, and the person who does not happen
//  to know Morse simply cannot pass. Reading it off and getting the timing
//  right is still quite hard enough.
//
//  All the timing lives in MorseKeyer, which takes its clock as an argument.
//  This view only turns touches into events and draws the result.
//

import SwiftUI
import UIKit

struct MorseRitual: View {

    /// What is about to be signed. The characters come off its name.
    let subject: String
    let onPass: () -> Void

    @State private var keyer: MorseKeyer
    @State private var didPass = false

    private let clock = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    init(subject: String, onPass: @escaping () -> Void) {
        self.subject = subject
        self.onPass = onPass
        _keyer = State(initialValue: MorseKeyer(subject: subject))
    }

    var body: some View {
        RitualScaffold(feature: .morseTranscriber,
                       headline: "Tap it out",
                       explanation: "\(keyer.target) - the first \(keyer.characters.count) "
                                  + "characters of the file's name, in Morse. Short press for "
                                  + "a dot, hold for a dash, pause to end a character.") {
            VStack(spacing: 20) {
                progress
                pad
                footnote
            }
        }
        .onReceive(clock) { _ in commit() }
    }

    // MARK: Pieces

    private var progress: some View {
        HStack(spacing: 10) {
            ForEach(Array(keyer.characters.enumerated()), id: \.offset) { position, character in
                Text(String(character))
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .foregroundStyle(position < keyer.index ? Color.yellow
                                     : position == keyer.index ? Color.primary : Color.secondary)
                    .opacity(position > keyer.index ? 0.35 : 1)
            }
        }
    }

    private var pad: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(keyer.isPressed ? Color.yellow.opacity(0.35) : Color(.secondarySystemBackground))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(keyer.isWrong ? Color.red : Color.yellow.opacity(0.5),
                                  lineWidth: 2))

            VStack(spacing: 8) {
                // What has been tapped so far, against what is wanted. The
                // empty state is blank rather than an ellipsis: three dots on
                // a Morse pad reads as three dots already entered.
                Text(verbatim: String(keyer.typed.map(\.rawValue)))
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .foregroundStyle(keyer.isWrong ? Color.red : Color.primary)
                    .frame(minHeight: 40)

                Text(verbatim: keyer.expected)
                    .font(.system(size: 20, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 150)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // A DragGesture with no minimum distance, rather than a tap: the press
        // and the release both have to be timed, and a tap gesture only
        // reports that one happened.
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in keyer.press(at: Date()) }
            .onEnded { _ in release() })
    }

    private var footnote: some View {
        VStack(spacing: 6) {
            Text(keyer.mistakes == 0
                 ? "No mistakes yet."
                 : "\(keyer.mistakes) character\(keyer.mistakes == 1 ? "" : "s") retaken.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Dot under \(Int(MorseKeyer.dashSeconds * 1000))ms, dash over. The character "
               + "ends after \(String(format: "%.1f", MorseKeyer.commitSeconds))s of quiet.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Events

    private func release() {
        guard let symbol = keyer.release(at: Date()) else { return }
        // The Taptic Engine answering back, as promised: a dot and a dash feel
        // different, so the tapping can be checked by hand as well as by eye.
        UIImpactFeedbackGenerator(style: symbol == .dot ? .light : .heavy).impactOccurred()
    }

    private func commit() {
        guard !didPass, let verdict = keyer.commitIfIdle(at: Date()) else { return }

        switch verdict {
        case .wrong:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .correct(let finished):
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if finished {
                didPass = true
                onPass()
            }
        }
    }
}
