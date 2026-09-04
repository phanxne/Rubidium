//
//  RadioactiveFeaturesView.swift
//  Rubidium
//
//  Settings › Radioactive Features.
//
//  Every switch here makes the app worse on purpose. The screen's job is to be
//  completely straight about what each one does before it is armed - the
//  features are the joke, and a user who cannot tell what they just turned on
//  is not in on it.
//

import SwiftUI

struct RadioactiveFeaturesView: View {

    @EnvironmentObject private var radioactive: RadioactiveStore
    @State private var confirmingDisableAll = false
    /// A ritual being rehearsed, so it can be tried without arming it and
    /// starting a real sign to find out what it does.
    @State private var rehearsing: RadioactiveFeature?
    /// The loot box, opened from here rather than by finishing a real sign.
    @State private var previewingGacha = false
    /// The shooter, played on its own. There is no job behind it here, so the
    /// signer half of the bar is already full and only the shooting is left.
    @State private var previewingDoom = false
    /// A review of an invented app, so the tone is visible before a real one
    /// gets it.
    @State private var previewingReview = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("These are meant to be annoying", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.yellow)

                    Text("Everything below gets in the way of signing on purpose. Nothing here "
                       + "is on unless you turn it on, and anything that can block a sign can "
                       + "be abandoned without losing the app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            if radioactive.activeCount > 0 {
                Section {
                    HStack {
                        Label("\(radioactive.activeCount) armed", systemImage: "bolt.fill")
                            .foregroundStyle(.yellow)
                        Spacer()
                        Button("Stand down", role: .destructive) {
                            confirmingDisableAll = true
                        }
                        .font(.callout.weight(.semibold))
                    }

                    if radioactive.rewritesPayload {
                        Label("Something armed will rewrite the app you sign.",
                              systemImage: "square.and.pencil")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }

            ForEach(RadioactiveFeature.Group.allCases) { group in
                Section {
                    ForEach(group.features) { feature in
                        row(for: feature)

                        // A meta feature is not a gate - it is a place to go.
                        // The link only appears once armed, so the screen and
                        // the switch never disagree about whether it is on.
                        if radioactive.isOn(feature) {
                            destination(for: feature)
                        }
                    }
                } header: {
                    Text(group.rawValue)
                } footer: {
                    Text(group.caption)
                }
            }
        }
        .navigationTitle("Radioactive Features")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $rehearsing) { feature in
            RitualGate(rituals: [feature]) { rehearsing = nil } onAbandon: { rehearsing = nil }
        }
        .fullScreenCover(isPresented: $previewingGacha) {
            GachaReveal(appName: "Something You Signed") { previewingGacha = false }
        }
        .fullScreenCover(isPresented: $previewingDoom) {
            DoomProgressScreen(jobFraction: 1, jobFinished: true) { previewingDoom = false }
        }
        .fullScreenCover(isPresented: $previewingReview) {
            AppReviewScreen(subject: ReviewSubject(name: "Sample App",
                                                   bundleIdentifier: "com.example.demo.sample",
                                                   sizeBytes: 612_000_000,
                                                   frameworkCount: 17,
                                                   extensionCount: 2,
                                                   bundleCount: 21,
                                                   mutationCount: 6,
                                                   signSeconds: 41,
                                                   version: "3.1.0")) {
                previewingReview = false
            }
        }
        .confirmationDialog("Turn everything off?",
                            isPresented: $confirmingDisableAll,
                            titleVisibility: .visible) {
            Button("Turn all off", role: .destructive) { radioactive.disableAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Disarms every radioactive feature. Your other settings are untouched.")
        }
    }

    /// The screen an armed meta feature opens, when it has one.
    @ViewBuilder private func destination(for feature: RadioactiveFeature) -> some View {
        switch feature {
        case .achievements:
            NavigationLink {
                AchievementsScreen()
            } label: {
                Label("Open Achievements", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .leaderboards:
            NavigationLink {
                LeaderboardsScreen()
            } label: {
                Label("Open Leaderboards", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .certificateRiskMarket:
            NavigationLink {
                CertificateMarketScreen()
            } label: {
                Label("Open Risk Market", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .uncomfortableOnboarding:
            NavigationLink {
                UncomfortableOnboardingReview()
            } label: {
                Label("Review your answers", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .gachaUnpacking:
            Button {
                previewingGacha = true
            } label: {
                Label("Preview the unpacking", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .doomProgressBar:
            Button {
                previewingDoom = true
            } label: {
                Label("Play it now", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        case .aiAppReview:
            Button {
                previewingReview = true
            } label: {
                Label("Read a sample review", systemImage: "chevron.right.circle")
                    .font(.callout.weight(.medium))
            }
        default:
            EmptyView()
        }
    }

    // MARK: Row

    private func row(for feature: RadioactiveFeature) -> some View {
        Toggle(isOn: radioactive.binding(for: feature)) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: feature.symbolName)
                        .foregroundStyle(.yellow)
                        .frame(width: 22)
                    Text(feature.title)
                }

                Text(feature.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if let requirement = feature.requirement {
                        Label(requirement, systemImage: "checkmark.shield")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    if feature.isImplemented {
                        // Only rituals rehearse through the gate. A ceremony
                        // feature has no pass/fail to walk through, so it gets
                        // its own row once armed rather than a button that
                        // opens a gate with nothing in it.
                        if feature.group == .rituals {
                            Button("Try it") { rehearsing = feature }
                                .font(.caption2.weight(.semibold))
                                .buttonStyle(.borderless)
                        }
                    } else {
                        Text("Not built yet")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}
