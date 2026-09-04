//
//  AppReviewer.swift
//  Rubidium
//
//  The worst App Store reviewer alive, assembled from real facts.
//
//  This is NOT a language model. Rubidium ships no model and loads none, and
//  a rule-based generator that called itself an AI would be the one dishonest
//  thing on a screen full of features that are otherwise exactly what they
//  say. What it is: a set of written lines, each attached to a fact the
//  signing pipeline actually observed - the size on disk, how many frameworks
//  were in there, how many extensions, how long it took, what the bundle
//  identifier looks like. The review is mean about things that are true.
//
//  Seeded on the bundle identifier, so the same app gets the same review
//  every time. A reviewer who changes their mind on re-read is not a
//  reviewer, they are a random number generator with opinions.
//

import Foundation

/// What the reviewer is allowed to know. Everything here comes off the real
/// signing result; nothing is invented.
struct ReviewSubject: Sendable {
    let name: String
    let bundleIdentifier: String?
    let sizeBytes: Int64
    let frameworkCount: Int
    let extensionCount: Int
    let bundleCount: Int
    let mutationCount: Int
    let signSeconds: TimeInterval
    let version: String?
}

struct AppReview: Sendable {
    let stars: Int
    let title: String
    let body: [String]
    let reviewer: String
    /// The observations the lines were drawn from, shown underneath so the
    /// review can be checked against the app rather than taken on faith.
    let evidence: [String]
}

enum AppReviewer {

    /// Reviewers, so the byline is not always the same person being unpleasant.
    private static let names = [
        "notarizedanger", "TapToRefund", "certificate_enjoyer",
        "one_star_only", "provisioning_pat", "EntitledUser1998",
    ]

    private static let openers = [
        "Downloaded this. Signed it myself. Still not sure why.",
        "I want the eleven minutes of my life back, and I did not even use it.",
        "Installed, opened once, and have thought about it every day since, unfavourably.",
        "Every so often an app comes along that makes you question the tooling. This is not it; it makes you question yourself.",
    ]

    private static let closers = [
        "Two stars would be generous, so here we are.",
        "I will be re-signing it next month anyway, which is the real tragedy.",
        "Do not @ me. Do not ship this. Both.",
        "The developer knows what they did.",
    ]

    static func write(about subject: ReviewSubject) -> AppReview {
        var picker = SeededPicker(seed: subject.bundleIdentifier ?? subject.name)

        var observations: [String] = []
        var evidence: [String] = []

        // Size.
        let megabytes = Double(subject.sizeBytes) / 1_000_000
        evidence.append("\(ByteCountFormatter.string(fromByteCount: subject.sizeBytes, countStyle: .file)) on disk")
        if megabytes > 400 {
            observations.append("It is \(Int(megabytes)) MB. For what. There is no answer to that "
                              + "question that reflects well on anybody.")
        } else if megabytes < 12 {
            observations.append("\(Int(megabytes)) MB, which I would call lean if I believed it "
                              + "was on purpose.")
        } else {
            observations.append("\(Int(megabytes)) MB, an amount of megabytes.")
        }

        // Frameworks.
        evidence.append("\(subject.frameworkCount) embedded framework\(subject.frameworkCount == 1 ? "" : "s")")
        if subject.frameworkCount > 12 {
            observations.append("\(subject.frameworkCount) embedded frameworks. At some point that "
                              + "stops being architecture and starts being hoarding.")
        } else if subject.frameworkCount == 0 {
            observations.append("Not one embedded framework, which is either discipline or an "
                              + "absence of ambition, and I know which way I would bet.")
        }

        // Extensions.
        if subject.extensionCount > 0 {
            evidence.append("\(subject.extensionCount) app extension\(subject.extensionCount == 1 ? "" : "s")")
            observations.append("Ships \(subject.extensionCount) app extension"
                              + "\(subject.extensionCount == 1 ? "" : "s"). Nobody has ever used "
                              + "one of those on purpose.")
        }

        // Identifier.
        if let identifier = subject.bundleIdentifier {
            evidence.append(identifier)
            if identifier.contains("test") || identifier.contains("demo") {
                observations.append("The bundle identifier still says \(identifier). Shipped "
                                  + "straight out of whatever afternoon produced it.")
            } else if identifier.split(separator: ".").count > 4 {
                observations.append("The bundle identifier has more segments than the app has "
                                  + "ideas.")
            }
        }

        // Duration.
        evidence.append(String(format: "signed in %.1fs", subject.signSeconds))
        if subject.signSeconds > 25 {
            observations.append(String(format: "Took %.0f seconds to sign. I have had shorter "
                                     + "relationships.", subject.signSeconds))
        }

        // Options.
        if subject.mutationCount > 4 {
            evidence.append("\(subject.mutationCount) signing options applied")
            observations.append("You applied \(subject.mutationCount) signing options to it. At "
                              + "that point you are not installing an app, you are performing "
                              + "surgery on one.")
        }

        if let version = subject.version {
            evidence.append("version \(version)")
        }

        // Two paragraphs, as promised. The first is the opener plus whatever
        // the pipeline noticed; the second is the sign-off.
        let firstHalf = observations.prefix(3).joined(separator: " ")
        let secondHalf = observations.dropFirst(3).joined(separator: " ")

        let body = [
            ([picker.pick(openers), firstHalf].filter { !$0.isEmpty }).joined(separator: " "),
            ([secondHalf, picker.pick(closers)].filter { !$0.isEmpty }).joined(separator: " "),
        ]

        return AppReview(stars: stars(for: subject),
                         title: title(for: subject, picker: &picker),
                         body: body,
                         reviewer: picker.pick(names),
                         evidence: evidence)
    }

    /// Never five. This reviewer has never given five stars to anything.
    private static func stars(for subject: ReviewSubject) -> Int {
        var score = 3
        if subject.sizeBytes > 400_000_000 { score -= 1 }
        if subject.frameworkCount > 12 { score -= 1 }
        if subject.extensionCount > 0 { score -= 1 }
        if subject.signSeconds > 25 { score -= 1 }
        return max(1, min(4, score))
    }

    private static let titles = [
        "Works, unfortunately",
        "It installed. That is the review.",
        "Why is it like this",
        "Fine, I suppose, if you have given up",
        "Not the worst thing I have signed this week",
    ]

    private static func title(for subject: ReviewSubject,
                              picker: inout SeededPicker) -> String {
        picker.pick(titles)
    }
}

/// Stable choices from a seed, so a given app gets a given review.
private struct SeededPicker {

    private var state: UInt64

    init(seed: String) {
        state = MarketNoise.hash(seed)
    }

    mutating func next() -> UInt64 {
        // xorshift64*, enough for picking list indices.
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }

    mutating func pick(_ options: [String]) -> String {
        guard !options.isEmpty else { return "" }
        return options[Int(next() % UInt64(options.count))]
    }
}
