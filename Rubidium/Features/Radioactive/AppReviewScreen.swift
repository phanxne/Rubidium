//
//  AppReviewScreen.swift
//  Rubidium
//

import SwiftUI

struct AppReviewScreen: View {

    let subject: ReviewSubject
    let onFinish: () -> Void

    private var review: AppReview { AppReviewer.write(about: subject) }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    card
                    evidence
                    disclaimer

                    Button(action: onFinish) {
                        Text("Sign it anyway")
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
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Review")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .kerning(1.4)
                .foregroundStyle(.secondary)
            Text(subject.name)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 44)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(1...5, id: \.self) { position in
                    Image(systemName: position <= review.stars ? "star.fill" : "star")
                        .foregroundStyle(position <= review.stars ? Color.orange : Color.secondary)
                        .font(.footnote)
                }
                Spacer()
                Text(review.reviewer)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(review.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(review.body.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground)))
    }

    /// The facts the lines were drawn from. Printed so the review can be
    /// checked against the app rather than taken on faith.
    private var evidence: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What it actually read")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(review.evidence, id: \.self) { line in
                Text("· " + line)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var disclaimer: some View {
        Text("Written by a rule set, not a model. Rubidium ships no model and loads none; "
           + "every line above is attached to something the signing pipeline measured. "
           + "The review changes nothing about the app.")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
