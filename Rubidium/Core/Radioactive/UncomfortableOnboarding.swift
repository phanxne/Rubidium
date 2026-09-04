//
//  UncomfortableOnboarding.swift
//  Rubidium
//
//  The questionnaire that replaces first launch when the feature is armed.
//
//  The questions are nosy about sideloading, not about the person: what you
//  are going to install, where the certificate came from, how many of these
//  apps you actually open. Uncomfortable because it is asking you to say the
//  quiet part, not because it is prying into anything real.
//
//  Answers never leave the device and never reach the signing pipeline. They
//  exist to be quoted back at you.
//

import Foundation

// MARK: - Questions

struct OnboardingQuestion: Identifiable, Hashable, Sendable {

    let id: String
    let prompt: String
    /// Shown under the prompt, in a smaller size. The part that makes it worse.
    let aside: String?
    let options: [String]

    static let all: [OnboardingQuestion] = [
        .init(id: "first",
              prompt: "What are you actually going to install first?",
              aside: "Not what you told yourself you would install.",
              options: ["A game I could have bought",
                        "Something pulled from the App Store",
                        "Something a stranger compiled",
                        "I would rather not say"]),

        .init(id: "opened",
              prompt: "The last app you sideloaded — did you open it more than twice?",
              aside: nil,
              options: ["Yes",
                        "Twice, generously",
                        "Once",
                        "I do not remember which one it was"]),

        .init(id: "certificate",
              prompt: "Where did your signing certificate come from?",
              aside: "There is no wrong answer. Some of them are worse.",
              options: ["I made it myself",
                        "A friend",
                        "A group chat",
                        "I would have to go and check"]),

        .init(id: "count",
              prompt: "How many apps are on this phone that you open in a normal week?",
              aside: nil,
              options: ["Under five",
                        "Five to ten",
                        "More than ten",
                        "I have never counted and would prefer to keep it that way"]),

        .init(id: "blame",
              prompt: "If this phone were unusable by morning, whose fault would that be?",
              aside: "Answer before you find out.",
              options: ["Mine",
                        "Apple's",
                        "Rubidium's",
                        "The phone's"]),

        .init(id: "ownApp",
              prompt: "How long have you been meaning to finish your own app?",
              aside: nil,
              options: ["I am not writing one",
                        "Under a month",
                        "Long enough that the tooling has changed",
                        "Please move on"]),

        .init(id: "hour",
              prompt: "What time is it where you are?",
              aside: "Rubidium already knows. It would like to hear you say it.",
              options: ["A reasonable hour",
                        "Late",
                        "Very late",
                        "It is tomorrow"]),
    ]
}

// MARK: - Store

@MainActor
final class UncomfortableOnboardingStore: ObservableObject {

    /// Question id to the option that was chosen.
    @Published private(set) var answers: [String: String]
    @Published private(set) var completed: Bool

    private static let answersKey = "onboarding.answers"
    private static let completedKey = "onboarding.completed"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.answers = defaults.dictionary(forKey: Self.answersKey) as? [String: String] ?? [:]
        self.completed = defaults.bool(forKey: Self.completedKey)
    }

    func answer(_ option: String, to question: OnboardingQuestion) {
        answers[question.id] = option
        defaults.set(answers, forKey: Self.answersKey)
    }

    func answer(to question: OnboardingQuestion) -> String? { answers[question.id] }

    func finish() {
        completed = true
        defaults.set(true, forKey: Self.completedKey)
    }

    /// Clears the answers and the completion flag, so the questionnaire runs
    /// again from the top.
    func reset() {
        answers = [:]
        completed = false
        defaults.removeObject(forKey: Self.answersKey)
        defaults.removeObject(forKey: Self.completedKey)
    }
}
