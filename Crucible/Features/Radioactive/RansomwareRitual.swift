//
//  RansomwareRitual.swift
//  Crucible
//
//  The .ipa is "locked" behind a memory puzzle: a pixel-art pattern flashes
//  once, then the grid goes blank and has to be redrawn from memory to "pay
//  the ransom". Getting it wrong deals a fresh pattern rather than failing
//  outright - true to the joke, the ransom does not stay paid.
//
//  Nothing here is real encryption. The payload is never touched; only the
//  screen between the user and the sign is.
//

import SwiftUI
import UIKit

struct RansomwareRitual: View {

    let onPass: () -> Void

    private enum Phase: Equatable {
        case showing(secondsLeft: Int)
        case drawing
        case wrong
        case paid
    }

    static let memorizeSeconds = 4

    @State private var puzzle = RansomwarePuzzle.random()
    @State private var phase: Phase = .showing(secondsLeft: RansomwareRitual.memorizeSeconds)
    @State private var attempts = 0

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        RitualScaffold(feature: .ransomwareFlow,
                       headline: headline,
                       explanation: explanation) {
            VStack(spacing: 20) {
                grid
                if case .drawing = phase {
                    Text("\(puzzle.matchingCells) of \(RansomwarePuzzle.cellCount) cells match "
                       + "the last look you got.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Pay the ransom", action: submit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                if attempts > 0 {
                    Text("\(attempts) ransom\(attempts == 1 ? "" : "s") paid and re-demanded.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .onReceive(clock) { _ in tick() }
    }

    // MARK: Pieces

    private var headline: String {
        switch phase {
        case .showing:  return "Memorize this"
        case .drawing:  return "Redraw it"
        case .wrong:    return "Wrong. Re-encrypting."
        case .paid:     return "Unlocked"
        }
    }

    private var explanation: String {
        switch phase {
        case .showing(let secondsLeft):
            return "The payload is locked behind this pattern. It disappears in "
                 + "\(secondsLeft)s - after that you redraw it from memory."
        case .drawing:
            return "Tap the cells back on exactly as shown, then pay the ransom."
        case .wrong:
            return "That did not match. A new pattern is being demanded."
        case .paid:
            return "Payload decrypted. Proceeding."
        }
    }

    private var grid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: RansomwarePuzzle.gridSize)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<RansomwarePuzzle.cellCount, id: \.self) { index in
                cell(at: index)
            }
        }
        .frame(maxWidth: 260)
    }

    private func cell(at index: Int) -> some View {
        let lit: Bool
        switch phase {
        case .showing, .wrong, .paid: lit = puzzle.pattern[index]
        case .drawing:                lit = puzzle.drawn[index]
        }

        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(lit ? Color.red : Color(.tertiarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .onTapGesture {
                guard phase == .drawing else { return }
                puzzle.toggle(index)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }

    // MARK: Events

    private func tick() {
        guard case .showing(let secondsLeft) = phase else { return }
        if secondsLeft <= 1 {
            phase = .drawing
        } else {
            phase = .showing(secondsLeft: secondsLeft - 1)
        }
    }

    private func submit() {
        guard case .drawing = phase else { return }
        if puzzle.isSolved {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            phase = .paid
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: onPass)
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            attempts += 1
            phase = .wrong
            puzzle = .random()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                phase = .showing(secondsLeft: Self.memorizeSeconds)
            }
        }
    }
}
