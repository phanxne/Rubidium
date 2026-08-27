//
//  RitualGate.swift
//  Crucible
//
//  Runs the armed rituals that stand between the user and a sign or install.
//
//  One rule shapes all of this: a ritual must always be abandonable. These are
//  jokes, and a joke that can strand someone's app halfway through signing is
//  just a bug with a funny description. Every ritual runs BEFORE any work
//  starts, so abandoning costs nothing and leaves nothing behind.
//

import SwiftUI

/// Presents each armed ritual in turn, then calls `onPass` exactly once.
struct RitualGate: View {

    let rituals: [RadioactiveFeature]
    /// What is about to be signed. Only the Morse ritual uses it - it takes
    /// the characters to be tapped off this name - but it is passed to the
    /// gate rather than looked up inside the ritual, because the gate is the
    /// only place that knows what the job is.
    var subject: String = "Crucible"
    let onPass: () -> Void
    let onAbandon: () -> Void

    @State private var index = 0

    var body: some View {
        NavigationStack {
            Group {
                if index < rituals.count {
                    ritual(rituals[index])
                        // Identity has to change with the step, or SwiftUI
                        // reuses the previous ritual's @State and the new one
                        // starts out already half-complete.
                        .id(rituals[index])
                } else {
                    Color.clear.onAppear(perform: onPass)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abandon", role: .cancel, action: onAbandon)
                }
                ToolbarItem(placement: .principal) {
                    if rituals.count > 1 && index < rituals.count {
                        Text("\(index + 1) of \(rituals.count)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .interactiveDismissDisabled()
        }
    }

    @ViewBuilder private func ritual(_ feature: RadioactiveFeature) -> some View {
        switch feature {
        case .jerkToInstall:   JerkRitual(onPass: advance)
        case .tiltedSigning:   TiltedSigningRitual(onPass: advance)
        case .batteryTax:      BatteryRitual(onPass: advance)
        case .thermalThrottle: ThermalRitual(onPass: advance)
        case .screamSigner:    ScreamRitual(onPass: advance)
        case .praiseToUse:     PraiseRitual(onPass: advance)
        case .morseTranscriber: MorseRitual(subject: subject, onPass: advance)
        case .flappySign:      FlappyRitual(onPass: advance)
        case .ransomwareFlow:  RansomwareRitual(onPass: advance)
        default:
            // Armed but not built yet. Passing straight through is the only
            // honest option: silently treating it as satisfied is better than
            // blocking a sign on a ritual that does not exist.
            UnbuiltRitual(feature: feature, onPass: advance)
        }
    }

    private func advance() {
        SideloadStatsStore.shared.recordRitual()
        index += 1
    }
}

// MARK: - Shared chrome

/// The common frame: a symbol, a title, an explanation, and whatever the
/// ritual needs underneath.
struct RitualScaffold<Content: View>: View {

    let feature: RadioactiveFeature
    let headline: String
    let explanation: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 16) {
                Image(systemName: feature.symbolName)
                    .font(.system(size: 52))
                    .foregroundStyle(.yellow)
                    .symbolRenderingMode(.hierarchical)

                Text(headline)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Spacer(minLength: 0)

            content
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
        }
        .navigationTitle(feature.title)
    }
}

// MARK: - Not yet built

private struct UnbuiltRitual: View {
    let feature: RadioactiveFeature
    let onPass: () -> Void

    var body: some View {
        RitualScaffold(feature: feature,
                       headline: "Not built yet",
                       explanation: "\(feature.title) is armed but has no behaviour "
                                  + "implemented. Continuing without it.") {
            Button("Continue", action: onPass)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}
