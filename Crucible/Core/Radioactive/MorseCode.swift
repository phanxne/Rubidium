//
//  MorseCode.swift
//  Crucible
//
//  The alphabet behind the Haptic Morse Transcriber, and the rule that turns
//  a filename into something a person can actually tap out.
//
//  International Morse, letters and digits only. Punctuation is left out on
//  purpose: filenames are full of dots, dashes and underscores, and asking
//  someone to tap ".-.-.-" for the dot in "app.ipa" stops being a joke and
//  starts being a hostage situation. Those characters are stripped instead.
//

import Foundation

enum MorseSymbol: Character, Sendable {
    case dot = "."
    case dash = "-"
}

enum MorseCode {

    /// How many characters of the filename have to be tapped.
    ///
    /// The blurb used to promise the whole filename. A real one - say
    /// "Delta-4.2.1-signed.ipa" - is over twenty characters, which at Morse
    /// speeds is several minutes of tapping for a joke that has long since
    /// landed. Five is enough to be genuinely annoying and short enough that
    /// people finish it.
    static let requiredCharacters = 5

    static let table: [Character: String] = [
        "A": ".-",    "B": "-...",  "C": "-.-.",  "D": "-..",   "E": ".",
        "F": "..-.",  "G": "--.",   "H": "....",  "I": "..",    "J": ".---",
        "K": "-.-",   "L": ".-..",  "M": "--",    "N": "-.",    "O": "---",
        "P": ".--.",  "Q": "--.-",  "R": ".-.",   "S": "...",   "T": "-",
        "U": "..-",   "V": "...-",  "W": ".--",   "X": "-..-",  "Y": "-.--",
        "Z": "--..",
        "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-",
        "5": ".....", "6": "-....", "7": "--...", "8": "---..", "9": "----.",
    ]

    static func pattern(for character: Character) -> String? {
        table[Character(character.uppercased())]
    }

    /// The characters the ritual will demand, taken off a filename.
    ///
    /// Extension dropped, everything without a Morse code stripped, uppercased,
    /// and cut to `requiredCharacters`. A name that has nothing tappable left
    /// in it - "___.ipa" - falls back to the app's own name, because a ritual
    /// with an empty target would pass instantly and read as broken.
    static func target(fromFilename filename: String) -> String {
        let stem = (filename as NSString).deletingPathExtension
        let tappable = stem.uppercased().filter { table[$0] != nil }
        guard !tappable.isEmpty else { return "CRUCI" }
        return String(tappable.prefix(requiredCharacters))
    }
}

/// The timing rules of the ritual, kept out of the view so they can be tested.
///
/// Everything is driven by an explicit `Date` rather than by reading the clock
/// internally: the whole behaviour is about durations between events, and a
/// type that reads `Date()` for itself can only be checked by tapping at it.
struct MorseKeyer {

    /// Press shorter than this is a dot, longer is a dash.
    static let dashSeconds = 0.22
    /// Silence this long ends the character and checks it.
    static let commitSeconds = 0.9

    enum Verdict: Equatable {
        /// The character matched. `finished` when it was the last one.
        case correct(finished: Bool)
        case wrong
    }

    let target: String

    private(set) var index = 0
    private(set) var typed: [MorseSymbol] = []
    private(set) var mistakes = 0
    private(set) var isWrong = false
    private(set) var isPressed = false

    private var pressedAt: Date?
    private var releasedAt: Date?

    init(subject: String) {
        target = MorseCode.target(fromFilename: subject)
    }

    var characters: [Character] { Array(target) }
    var current: Character? { index < characters.count ? characters[index] : nil }
    var expected: String { current.flatMap { MorseCode.pattern(for: $0) } ?? "" }
    var isComplete: Bool { index >= characters.count }

    mutating func press(at now: Date) {
        guard !isComplete, pressedAt == nil else { return }
        pressedAt = now
        isPressed = true
        isWrong = false
    }

    /// Returns the symbol that was entered, or nil if there was no press open.
    @discardableResult
    mutating func release(at now: Date) -> MorseSymbol? {
        guard let start = pressedAt else { return nil }
        pressedAt = nil
        isPressed = false
        let symbol: MorseSymbol = now.timeIntervalSince(start) < Self.dashSeconds ? .dot : .dash
        typed.append(symbol)
        releasedAt = now
        return symbol
    }

    /// Ends the character if the pause has run long enough. Returns nil while
    /// there is nothing to judge yet.
    mutating func commitIfIdle(at now: Date) -> Verdict? {
        guard !isComplete, pressedAt == nil, !typed.isEmpty,
              let last = releasedAt,
              now.timeIntervalSince(last) >= Self.commitSeconds else { return nil }

        let entered = String(typed.map(\.rawValue))
        let wanted = expected
        typed = []
        releasedAt = nil

        guard entered == wanted else {
            // Only the character is lost, not the whole name. Losing five
            // characters of tapping to one mistimed hold is not a joke any
            // more, it is a reason to force-quit the app.
            mistakes += 1
            isWrong = true
            return .wrong
        }

        index += 1
        return .correct(finished: isComplete)
    }
}
