//
//  AddSourceSheet.swift
//  Rubidium
//

import SwiftUI

struct AddSourceSheet: View {

    @EnvironmentObject private var sources: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorMessage: String?

    var body: some View {
        NavStack {
            Form {
                Section {
                    // The placeholder is verbatim: as a plain literal it is
                    // read as Markdown and drawn as a blue link, which looks
                    // like a value already filled in.
                    TextField("Repository URL", text: $urlText,
                              prompt: Text(verbatim: "https://example.com/apps.json"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(isAdding)
                } header: {
                    Text("Repository URL")
                } footer: {
                    Text("Paste the raw JSON URL. AltStore and SideStore sources both work "
                       + "without modification, and altstore:// links are accepted too.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if hasClipboardText {
                    Section {
                        Button {
                            if let clipboard = clipboardSuggestion { urlText = clipboard }
                        } label: {
                            Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                        }
                    }
                }
            }
            .navigationTitle("Add Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isAdding)
                }
                ToolbarItem(placement: .primaryAction) {
                    if isAdding {
                        ProgressView()
                    } else {
                        Button("Add") { add() }
                            .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                            .font(.body.weight(.semibold))
                    }
                }
            }
        }
    }

    /// Whether the pasteboard holds text. `hasStrings` does not read the
    /// contents, so it does not raise the paste banner or prompt; the text
    /// itself is read only when the user taps the button.
    private var hasClipboardText: Bool {
        UIPasteboard.general.hasStrings
    }

    /// The clipboard text, if it plausibly holds a repository URL. Read on
    /// demand from the button action only.
    private var clipboardSuggestion: String? {
        guard let text = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text.count < 300,
              text.lowercased().hasPrefix("http") || text.lowercased().hasPrefix("altstore://")
        else { return nil }
        return text
    }

    private func add() {
        isAdding = true
        errorMessage = nil

        Task { @MainActor in
            do {
                try await sources.add(urlString: urlText)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isAdding = false
            }
        }
    }
}
