//
//  AddSourceSheet.swift
//  Crucible
//

import SwiftUI

struct AddSourceSheet: View {

    @EnvironmentObject private var sources: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/apps.json", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .disabled(isAdding)
                } header: {
                    Text("Repository URL")
                } footer: {
                    Text("Paste the raw JSON URL. AltStore and SideStore repositories both work "
                       + "without modification, and altstore:// links are accepted too.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if let clipboard = clipboardSuggestion {
                    Section {
                        Button {
                            urlText = clipboard
                        } label: {
                            HStack {
                                Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                                Spacer()
                                Text(clipboard)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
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
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    /// Offers the clipboard only when it plausibly holds a repository URL.
    private var clipboardSuggestion: String? {
        guard let text = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text != urlText,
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
