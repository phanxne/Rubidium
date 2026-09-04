//
//  RadioactiveFeatures.swift
//  Crucible
//
//  Deliberately obstructive features, and the switches that arm them.
//
//  Everything in here exists to make signing worse on purpose. That is the
//  point, so the rules are strict rather than loose:
//
//    * Every feature is off until the user turns it on. Nothing here may ever
//      default to on, and nothing may turn itself on.
//    * A feature that can block a sign or an install must be able to be
//      abandoned. An obstacle the user cannot back out of is a bug, not a joke.
//    * None of these change what gets signed unless the feature says it does.
//      The three that do are marked `rewritesPayload` and are called out in the
//      UI, because a patched binary that will not launch is indistinguishable
//      from a signing failure once it is on the home screen.
//

import Combine
import Foundation
import SwiftUI

// MARK: - Catalogue

enum RadioactiveFeature: String, CaseIterable, Identifiable, Sendable {

    // Rituals - stand between the user and a completed sign.
    case screamSigner
    case tiltedSigning
    case morseTranscriber
    case thermalThrottle
    case batteryTax
    case praiseToUse
    case flappySign
    case ransomwareFlow
    case jerkToInstall

    // Ceremony - change how the work presents itself while it runs.
    case doomProgressBar
    case gachaUnpacking
    case aiAppReview

    // Payload - rewrite the app being signed.
    case injectedAds
    case variableGravity
    case randomColors

    // Meta - everything that accretes around the act of sideloading.
    case achievements
    case leaderboards
    case certificateRiskMarket
    case uncomfortableOnboarding

    var id: String { rawValue }

    // MARK: Grouping

    enum Group: String, CaseIterable, Identifiable {
        case rituals   = "Rituals"
        case ceremony  = "Ceremony"
        case payload   = "Payload"
        case meta      = "Meta"

        var id: String { rawValue }

        var caption: String {
            switch self {
            case .rituals:
                return "Things you have to do before Crucible will finish the job."
            case .ceremony:
                return "What happens on screen while it works."
            case .payload:
                return "Changes written into the app you are signing, not into Crucible."
            case .meta:
                return "Everything that accumulates around the habit."
            }
        }

        var features: [RadioactiveFeature] {
            RadioactiveFeature.allCases.filter { $0.group == self }
        }
    }

    var group: Group {
        switch self {
        case .screamSigner, .tiltedSigning, .morseTranscriber, .thermalThrottle,
             .batteryTax, .praiseToUse, .flappySign, .ransomwareFlow, .jerkToInstall:
            return .rituals
        case .doomProgressBar, .gachaUnpacking, .aiAppReview:
            return .ceremony
        case .injectedAds, .variableGravity, .randomColors:
            return .payload
        case .achievements, .leaderboards, .certificateRiskMarket, .uncomfortableOnboarding:
            return .meta
        }
    }

    // MARK: Presentation

    var title: String {
        switch self {
        case .screamSigner:           return "Scream Signer"
        case .tiltedSigning:          return "Tilted Signing Engine"
        case .morseTranscriber:       return "Haptic Morse Transcriber"
        case .thermalThrottle:        return "Thermal Throttle Mode"
        case .batteryTax:             return "Battery Percentage Tax"
        case .praiseToUse:            return "Praise To Use"
        case .flappySign:             return "Flappy Sign"
        case .ransomwareFlow:         return "Ransomware Installation Flow"
        case .jerkToInstall:          return "Jerk to Install"
        case .doomProgressBar:        return "DOOM Progress Bars"
        case .gachaUnpacking:         return "Gacha-Style Unpacking"
        case .aiAppReview:            return "On-Device App Review"
        case .injectedAds:            return "Injected Local Ads"
        case .variableGravity:        return "Variable Gravity UI"
        case .randomColors:           return "Random Colors"
        case .achievements:           return "Achievements"
        case .leaderboards:           return "Sideload Leaderboards"
        case .certificateRiskMarket:  return "Certificate Risk Market"
        case .uncomfortableOnboarding:return "Uncomfortable Onboarding"
        }
    }

    /// What arming this switch actually does. Written plainly: the feature is
    /// the joke, the description does not need to be.
    var blurb: String {
        switch self {
        case .screamSigner:
            return "Signing will not start until you scream into the microphone. Crucible "
                 + "calls it audio entropy for the key hash. It is not. The louder you are, "
                 + "the faster the progress bar moves."
        case .tiltedSigning:
            return "Hold the phone flat for the entire sign and install. Tilt more than 5° "
                 + "on any axis and it fails instantly, plays breaking glass, and deletes the "
                 + "extracted payload. Start again."
        case .morseTranscriber:
            return "Signing will not start until you tap out the first "
                 + "\(MorseCode.requiredCharacters) characters of the app's name in Morse "
                 + "code. The Taptic Engine answers each character back so you can tell how "
                 + "badly it is going."
        case .thermalThrottle:
            return "Refuses to sign on a cool chip. Crucible runs a prime-number loop until "
                 + "the device reaches roughly 42°C, then declares the binary warm forged and "
                 + "proceeds."
        case .batteryTax:
            return "Below 20% battery, every validation step runs twice and the payload will "
                 + "not be written until the phone is on a charger. Signing is a luxury and "
                 + "you are poor."
        case .praiseToUse:
            return "Say something nice about Crucible, out loud, and mean it. Local speech "
                 + "recognition decides whether you meant it. Nothing leaves the device, "
                 + "including your dignity."
        case .flappySign:
            return "Fly a bird through \(FlappyWorld.gapsToClear) gaps in a row before the "
                 + "sign begins. Hitting anything puts you back to zero. The pipes do not get "
                 + "easier and there is no skip button."
        case .ransomwareFlow:
            return "Once the .ipa is extracted, it is locked behind a puzzle. Fail it and "
                 + "Crucible re-encrypts the payload and demands a ransom: draw the pixel art "
                 + "it asks for to get your app back."
        case .jerkToInstall:
            return "Shake the phone, hard, for ten unbroken seconds to trigger the install. "
                 + "Stopping early resets the counter."
        case .doomProgressBar:
            return "Replaces the progress bar with a playable shooter. Progress only advances "
                 + "while you are killing things. Stop shooting and the install stops with you."
        case .gachaUnpacking:
            return "Every install becomes a loot box. Common apps drop straight away; a rare "
                 + "pull holds the screen for a ten-second light show before you are allowed "
                 + "to have your app. The rarity changes nothing about the app."
        case .aiAppReview:
            return "After signing, the app gets two paragraphs from the worst App Store "
                 + "reviewer alive - drawn from what the pipeline actually measured: its size, "
                 + "its frameworks, its extensions, how long it took. A rule set, not a model. "
                 + "It signs regardless."
        case .injectedAds:
            return "Patches fake retro popup ads into the app before signing. They appear at "
                 + "random inside the app, every launch, forever. Nothing is served from the "
                 + "network — the ads are fake and local."
        case .variableGravity:
            return "Patches a physics engine into the app's views. Hold the phone upright and "
                 + "its buttons and labels slide slowly to the bottom of the screen and settle "
                 + "in a heap."
        case .randomColors:
            return "Finds the colour values throughout the app and replaces every one of them "
                 + "with something else. The result is legible by coincidence only."
        case .achievements:
            return "Tiered achievements for signing, installing and surviving the features on "
                 + "this screen, with a celebration when one lands."
        case .leaderboards:
            return "Local records: heaviest .ipa installed, most apps signed in one night, "
                 + "longest certificate-refresh streak, most signs completed after 3am."
        case .certificateRiskMarket:
            return "A fake market where you take a position on how long a public enterprise "
                 + "certificate survives before Apple revokes it. No real money and no real "
                 + "certificates change hands."
        case .uncomfortableOnboarding:
            return "Replaces first launch with a questionnaire that asks what you are actually "
                 + "going to install, in uncomfortable detail, and remembers your answers."
        }
    }

    var symbolName: String {
        switch self {
        case .screamSigner:           return "mic.fill"
        case .tiltedSigning:          return "gyroscope"
        case .morseTranscriber:       return "dot.radiowaves.left.and.right"
        case .thermalThrottle:        return "thermometer.sun.fill"
        case .batteryTax:             return "bolt.batteryblock.fill"
        case .praiseToUse:            return "hands.clap.fill"
        case .flappySign:             return "bird.fill"
        case .ransomwareFlow:         return "lock.fill"
        case .jerkToInstall:          return "iphone.radiowaves.left.and.right"
        case .doomProgressBar:        return "gamecontroller.fill"
        case .gachaUnpacking:         return "sparkles"
        case .aiAppReview:            return "star.bubble.fill"
        case .injectedAds:            return "megaphone.fill"
        case .variableGravity:        return "arrow.down.circle.fill"
        case .randomColors:           return "paintbrush.pointed.fill"
        case .achievements:           return "trophy.fill"
        case .leaderboards:           return "list.number"
        case .certificateRiskMarket:  return "chart.line.uptrend.xyaxis"
        case .uncomfortableOnboarding:return "questionmark.bubble.fill"
        }
    }

    // MARK: Consequences

    /// Rewrites the app being signed, so a failure shows up as an app that will
    /// not launch rather than as an error in Crucible.
    var rewritesPayload: Bool {
        switch self {
        case .injectedAds, .variableGravity, .randomColors: return true
        default: return false
        }
    }

    /// Stands between the user and a finished sign or install, so it needs a
    /// way out.
    var blocksCompletion: Bool { group == .rituals || self == .doomProgressBar }

    /// When in the pipeline a feature gets in the way.
    enum Stage {
        /// Must be satisfied before signing begins. Abandoning costs nothing,
        /// because no work has started.
        case beforeSigning
        /// Must be satisfied before the app is handed to iOS to install.
        case beforeInstalling
        /// Watches while the job runs, and can fail it partway through.
        case duringJob
        /// Not part of the pipeline at all.
        case none
    }

    var stage: Stage {
        switch self {
        case .thermalThrottle, .batteryTax, .screamSigner, .praiseToUse,
             .morseTranscriber, .flappySign, .ransomwareFlow:
            return .beforeSigning
        case .jerkToInstall:
            return .beforeInstalling
        case .tiltedSigning, .doomProgressBar:
            return .duringJob
        default:
            return .none
        }
    }

    /// Whether the behaviour behind this switch exists yet. The catalogue is
    /// complete; the implementations land one at a time, and a switch that
    /// silently does nothing is worse than one that says so.
    var isImplemented: Bool {
        switch self {
        case .jerkToInstall, .batteryTax, .thermalThrottle,
             .achievements, .leaderboards, .certificateRiskMarket,
             .uncomfortableOnboarding, .gachaUnpacking, .doomProgressBar,
             .aiAppReview, .screamSigner, .praiseToUse, .morseTranscriber, .flappySign,
             .ransomwareFlow, .tiltedSigning,
             .randomColors, .injectedAds, .variableGravity: return true
        default: return false
        }
    }

    /// Hardware the feature cannot run without. Nil when it works anywhere.
    var requirement: String? {
        switch self {
        case .screamSigner:  return "Microphone"
        case .praiseToUse:   return "Microphone, speech"
        case .tiltedSigning, .jerkToInstall: return "Motion"
        default: return nil
        }
    }
}

// MARK: - Store

/// Which radioactive features are armed.
///
/// UserDefaults rather than Core Data: this is a flat set of booleans with no
/// relationships and no history, and it has to be readable from the signing
/// pipeline without touching a managed object context.
@MainActor
final class RadioactiveStore: ObservableObject {

    private static let prefix = "radioactive."

    @Published private(set) var enabled: Set<RadioactiveFeature> = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.enabled = Set(RadioactiveFeature.allCases.filter {
            defaults.bool(forKey: Self.prefix + $0.rawValue)
        })
    }

    func isOn(_ feature: RadioactiveFeature) -> Bool { enabled.contains(feature) }

    func set(_ feature: RadioactiveFeature, on: Bool) {
        if on { enabled.insert(feature) } else { enabled.remove(feature) }
        defaults.set(on, forKey: Self.prefix + feature.rawValue)
    }

    func binding(for feature: RadioactiveFeature) -> Binding<Bool> {
        Binding(get: { self.isOn(feature) },
                set: { self.set(feature, on: $0) })
    }

    /// One switch to stand everything down, for when the joke stops being funny
    /// halfway through a sign.
    func disableAll() {
        for feature in enabled { defaults.set(false, forKey: Self.prefix + feature.rawValue) }
        enabled.removeAll()
    }

    var activeCount: Int { enabled.count }

    /// True when anything armed will rewrite the signed app.
    var rewritesPayload: Bool { enabled.contains { $0.rewritesPayload } }

    /// Armed features that gate `stage`, in catalogue order so the sequence a
    /// user is put through is stable rather than set-iteration order.
    func rituals(for stage: RadioactiveFeature.Stage) -> [RadioactiveFeature] {
        RadioactiveFeature.allCases.filter { $0.stage == stage && enabled.contains($0) }
    }
}

