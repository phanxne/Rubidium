//
//  InstallSheet.swift
//  Rubidium
//
//  Progress for one install, and the handoff explanation.
//

import SwiftUI

struct InstallSheet: View {

    @ObservedObject var job: InstallJob

    @EnvironmentObject private var installer: InstallCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var showingLog = false

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                status
                Divider()
                if showingLog {
                    logView
                } else {
                    Spacer()
                }
            }
            .navigationTitle("Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(job.stage.isTerminal ? "Done" : "Hide") {
                        // Only once it is actually finished: `installer.jobs`
                        // has no other cleanup path (`clearFinished()` had no
                        // caller), so a running job dismissed here would be
                        // the last anyone could reach it while it works.
                        if job.stage.isTerminal { installer.dismiss(job) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(showingLog ? "Hide log" : "Show log") {
                        withAnimation { showingLog.toggle() }
                    }
                    .font(.caption)
                }
            }
        }
        .interactiveDismissDisabled(job.stage == .signing)
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.displayName).font(.headline)
                    Text(job.stage.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                icon
            }

            switch job.stage {
            case .queued, .signing, .serving, .awaitingSystem:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: job.fraction)
                    Text(job.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

            case .handedOff:
                handoffExplanation

            case .failed(let message):
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)

                if !showingLog {
                    Button("Show log") { withAnimation { showingLog = true } }
                        .font(.caption.weight(.medium))
                }
            }
        }
        .padding(16)
    }

    /// The handoff is one-way, so this explains what to expect rather than
    /// claiming an outcome Rubidium cannot observe.
    private var handoffExplanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if targetEnvironment(simulator)
            // sim-installd answers, unlike iOS, so this is an outcome.
            Label("Installed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline.weight(.medium))

            Text(job.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #else
            Label("Handed off to iOS", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline.weight(.medium))

            Text("Confirm the install prompt, then watch the icon appear on your home screen. "
               + "iOS does not report the result back, so Rubidium cannot confirm it succeeded.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif

            if job.serverGraceRemaining > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Keeping the local server up for \(job.serverGraceRemaining)s")
                            .font(.caption.monospacedDigit())
                    }
                    Text("Stay in Rubidium until the download finishes. iOS only grants a short "
                       + "window of background execution, and the server stops when it ends.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Give it more time") {
                        installer.extendGracePeriod(for: job)
                    }
                    .font(.caption.weight(.medium))

                    if let url = job.servedURL {
                        Button("Open the served address in Safari") {
                            UIApplication.shared.open(url)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch job.stage {
        case .queued, .signing, .serving, .awaitingSystem:
            ProgressView()
        case .handedOff:
            Image(systemName: "iphone.badge.play")
                .font(.title2)
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .font(.title2)
                .foregroundStyle(.red)
        }
    }

    // MARK: Log

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(job.logLines.enumerated()), id: \.offset) { index, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(line.lowercased().contains("failed")
                                             || line.lowercased().contains("error")
                                             ? Color.red : Color.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(12)
            }
            .background(Color(.secondarySystemBackground))
            .onChange(of: job.logLines.count) { count in
                withAnimation { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
    }
}
