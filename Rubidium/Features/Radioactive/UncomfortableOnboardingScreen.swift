//
//  UncomfortableOnboardingScreen.swift
//  Rubidium
//

import SwiftUI

// MARK: - The questionnaire

struct UncomfortableOnboardingFlow: View {

    @EnvironmentObject private var onboarding: UncomfortableOnboardingStore
    @EnvironmentObject private var radioactive: RadioactiveStore

    /// Called when the flow is over, either finished or abandoned.
    let onEnd: () -> Void

    @State private var index = 0
    @State private var showingClose = false

    private var questions: [OnboardingQuestion] { OnboardingQuestion.all }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            if showingClose {
                summary
            } else {
                question
                    // Without an identity per question, SwiftUI reuses the
                    // buttons and the selection flashes across from the
                    // previous answer.
                    .id(questions[index].id)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
        }
        .animation(.snappy, value: index)
        .animation(.snappy, value: showingClose)
    }

    // MARK: Question

    private var question: some View {
        let current = questions[index]

        return VStack(alignment: .leading, spacing: 0) {
            header

            Spacer(minLength: 24)

            Text(current.prompt)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)

            if let aside = current.aside {
                Text(aside)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 24)

            VStack(spacing: 10) {
                ForEach(current.options, id: \.self) { option in
                    Button {
                        onboarding.answer(option, to: current)
                        advance()
                    } label: {
                        HStack {
                            Text(option)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(24)
    }

    /// Progress and the way out, on one line, so neither can sit on top of
    /// the other on a narrow screen.
    private var header: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(questions.indices, id: \.self) { position in
                    Capsule()
                        .fill(position <= index ? Color.yellow : Color.secondary.opacity(0.25))
                        .frame(height: 4)
                }
            }

            leaveButton
        }
        .padding(.top, 44)
    }

    private func advance() {
        if index + 1 < questions.count {
            index += 1
        } else {
            onboarding.finish()
            showingClose = true
        }
    }

    // MARK: Summary

    private var summary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Noted.")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("Rubidium will not bring any of this up again unless you do. "
                       + "Nothing here left the device.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 60)

                OnboardingAnswerList()

                Button {
                    onEnd()
                } label: {
                    Text("Start sideloading")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.yellow))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }
            .padding(24)
        }
    }

    // MARK: Leaving

    /// The way out. It disarms the feature rather than just dismissing, so the
    /// questionnaire does not reappear on the next launch to ask again.
    private var leaveButton: some View {
        Button("Leave") {
            radioactive.set(.uncomfortableOnboarding, on: false)
            onEnd()
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize()
    }
}

// MARK: - Review

struct UncomfortableOnboardingReview: View {

    @EnvironmentObject private var onboarding: UncomfortableOnboardingStore

    var body: some View {
        List {
            Section {
                OnboardingAnswerList()
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            } header: {
                Text("What you said")
            } footer: {
                Text("Stored on this device only, and read by nothing except this screen.")
            }

            Section {
                Button(role: .destructive) { onboarding.reset() } label: {
                    Text("Ask me again")
                }
            } footer: {
                Text("Clears every answer. The questionnaire runs from the top on the "
                   + "next launch.")
            }
        }
        .navigationTitle("Your Answers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The answered questions, in order. Shared by the closing screen and the
/// review screen so they can never drift apart.
private struct OnboardingAnswerList: View {

    @EnvironmentObject private var onboarding: UncomfortableOnboardingStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let answered = OnboardingQuestion.all.filter { onboarding.answer(to: $0) != nil }

            if answered.isEmpty {
                Text("Nothing answered yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(answered) { question in
                VStack(alignment: .leading, spacing: 3) {
                    Text(question.prompt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(onboarding.answer(to: question) ?? "")
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
