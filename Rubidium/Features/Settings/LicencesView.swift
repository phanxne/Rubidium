//
//  LicencesView.swift
//  Rubidium
//
//  The full licence texts that ship inside the app. The IPA on GitHub Releases
//  is a binary copy of Rubidium, zsign and OpenSSL, and all three licences ask
//  for their text to travel with binary copies: GPL-3.0 for Rubidium itself,
//  MIT for zsign and Apache-2.0 for OpenSSL.
//

import SwiftUI

/// One licence bundled in Resources/Licences.
enum BundledLicence: String, CaseIterable, Identifiable {
    case rubidium = "Rubidium"
    case zsign
    case openSSL = "OpenSSL"

    var id: String { rawValue }

    var name: String { rawValue }

    var licenceName: String {
        switch self {
        case .rubidium: return "GNU General Public License v3.0"
        case .zsign:    return "MIT License"
        case .openSSL:  return "Apache License 2.0"
        }
    }

    /// The file's name in the app bundle, without its extension.
    var resourceName: String { "Licence-\(rawValue)" }

    /// The licence's full text, or nil if the file is missing from the bundle.
    var text: String? {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "txt") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct LicencesView: View {

    var body: some View {
        List(BundledLicence.allCases) { licence in
            NavigationLink {
                LicenceTextView(licence: licence)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(licence.name)
                    Text(licence.licenceName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LicenceTextView: View {

    let licence: BundledLicence

    /// Split into paragraphs so the lazy stack only lays out what is on screen.
    /// The GPL is about 35,000 characters, which is slow to lay out as one Text.
    private let paragraphs: [Paragraph]

    init(licence: BundledLicence) {
        self.licence = licence
        let text = licence.text ?? "The licence text is missing from this build."
        paragraphs = Self.reflow(text)
            .enumerated()
            .map { Paragraph(id: $0.offset, text: $0.element) }
    }

    /// The files are wrapped at about 72 columns for a terminal. On a phone
    /// those hard breaks land mid-line, so each paragraph is joined back into
    /// one line and left to wrap at the screen's width.
    static func reflow(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { paragraph in
                paragraph
                    .split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                    .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(paragraphs) { paragraph in
                    Text(verbatim: paragraph.text)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
            .padding()
        }
        .navigationTitle(licence.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Paragraph: Identifiable {
        let id: Int
        let text: String
    }
}
