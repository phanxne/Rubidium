//
//  LogsView.swift
//  Rubidium
//
//  Settings › Signing Logs.
//
//  Every failed sign is worth keeping: zsign's output is the only thing that
//  explains a failure, and it is routinely needed hours later when reporting a
//  problem. Logs are written by the sign sheet's export action and never
//  discarded automatically - they are a few kilobytes each.
//

import SwiftUI

struct LogsView: View {

    @State private var logs: [LogFile] = []
    @State private var shareURL: URL?

    struct LogFile: Identifiable {
        let url: URL
        let modifiedAt: Date
        let size: Int64

        var id: URL { url }
        var name: String { url.lastPathComponent }
    }

    var body: some View {
        List {
            if logs.isEmpty {
                Section {
                    Text("No logs saved. Export one from the share button on a signing screen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(logs) { log in
                        NavigationLink {
                            LogDetailView(log: log)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(log.name)
                                    .font(.callout.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(log.modifiedAt.formatted(date: .abbreviated,
                                                              time: .shortened)
                                     + " · "
                                     + ByteCountFormatter.string(fromByteCount: log.size,
                                                                 countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                try? FileManager.default.removeItem(at: log.url)
                                reload()
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                shareURL = log.url
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .tint(.accentColor)
                        }
                    }
                } footer: {
                    Text("Logs can contain the bundle identifiers and file paths of apps you "
                       + "signed. They never contain the certificate password - it is redacted "
                       + "before the command line is written.")
                }

                Section {
                    Button(role: .destructive) {
                        for log in logs { try? FileManager.default.removeItem(at: log.url) }
                        reload()
                    } label: {
                        Label("Delete all logs", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Signing Logs")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .sheet(item: Binding(get: { shareURL.map(ExportedFile.init) },
                             set: { shareURL = $0?.url })) { file in
            ShareSheet(items: [file.url])
        }
    }

    private func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: Paths.logs,
            includingPropertiesForKeys: keys)) ?? []

        logs = entries.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return LogFile(url: url,
                           modifiedAt: values?.contentModificationDate ?? .distantPast,
                           size: Int64(values?.fileSize ?? 0))
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }
}

// MARK: - Detail

struct LogDetailView: View {

    let log: LogsView.LogFile

    @State private var contents = ""
    @State private var sharing = false

    var body: some View {
        ScrollView {
            Text(contents)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .background(Color(.secondarySystemBackground))
        .navigationTitle(log.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    sharing = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share")
            }
        }
        .task {
            contents = (try? String(contentsOf: log.url, encoding: .utf8))
                ?? "This log could not be read."
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: [log.url])
        }
    }
}
