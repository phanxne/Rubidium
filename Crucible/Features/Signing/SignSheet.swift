//
//  SignSheet.swift
//  Crucible
//
//  Runs one signing job and shows what it is doing.
//
//  The log is shown live rather than only on failure. Signing is slow enough
//  that a silent progress bar reads as a hang, and when it does fail the log is
//  the only thing that explains why.
//

import SwiftUI
import UIKit

@MainActor
final class SignJob: ObservableObject {

    enum State: Equatable {
        case idle
        case running
        case succeeded(SigningSummary)
        case failed(String)
    }

    struct SigningSummary: Equatable {
        let outputURL: URL?
        let bundleCount: Int
        let mutationCount: Int
        let duration: TimeInterval
        let wasDryRun: Bool
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var stage: SignStage = .preparing
    @Published private(set) var fraction: Double = 0
    @Published private(set) var detail: String = ""
    @Published private(set) var logLines: [String] = []
    @Published private(set) var bundles: [MachOBundle] = []
    @Published private(set) var mutations: [MutationRecord] = []

    private(set) var fullLogText: String = ""

    var isRunning: Bool { state == .running }

    func run(item: LibraryItem,
             certificate: StoredCertificate,
             options: SigningOptions,
             certificates: CertificateStore,
             library: LibraryStore,
             tweaks: TweakStore,
             tiltCancelFlag: SignCancelFlag? = nil,
             radioactivePayload: RadioactivePayload = RadioactivePayload()) async {

        state = .running
        logLines = []
        fraction = 0
        stage = .preparing

        do {
            let material = try certificates.material(for: certificate)

            let outputName = "\(UUID().uuidString).ipa"
            let output = Paths.signed.appendingPathComponent(outputName)

            var dylibs = tweaks.dylibs(for: options.injectedTweakIDs)
            if radioactivePayload.needsPayloadDylib, let payloadDylib = PayloadDylibLocator.url {
                dylibs.append(payloadDylib)
            }

            let request = SigningRequest(
                inputIPA: item.fileURL,
                outputIPA: output,
                certificate: material,
                options: options,
                injectedDylibs: dylibs,
                elleKit: options.replaceSubstrateWithElleKit
                    ? tweaks.elleKit?.dylibURLs.first
                    : nil,
                radioactivePayload: radioactivePayload)

            let result = try await SigningService.shared.sign(
                request,
                onLogLine: { [weak self] line in
                    Task { @MainActor in self?.appendLog(line) }
                },
                isCancelled: tiltCancelFlag.map { flag in { flag.isTripped } },
                progress: { [weak self] update in
                    Task { @MainActor in
                        self?.stage = update.stage
                        self?.fraction = update.fraction
                        self?.detail = update.detail
                    }
                }
            )

            bundles = result.bundles
            mutations = result.mutations
            fullLogText = result.logText

            if let outputURL = result.outputIPA {
                try library.registerSigned(fileURL: outputURL,
                                           displayName: result.displayName ?? item.displayName,
                                           bundleIdentifier: result.resolvedBundleIdentifier
                                             ?? result.originalBundleIdentifier,
                                           version: result.version,
                                           originalItemID: item.id,
                                           certificateID: certificate.id,
                                           sourceName: item.sourceName)
            }

            // A dry run produces no output and is not a sign, so it must not
            // count toward records or achievements.
            if !result.wasDryRun {
                SideloadStatsStore.shared.recordSign(bytes: fileSize(of: result.outputIPA),
                                                     duration: result.duration)
            }

            state = .succeeded(SigningSummary(outputURL: result.outputIPA,
                                              bundleCount: result.bundles.count,
                                              mutationCount: result.mutations.count,
                                              duration: result.duration,
                                              wasDryRun: result.wasDryRun))
        } catch {
            // Surface zsign's own words, not a paraphrase.
            appendLog("")
            appendLog("FAILED: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    func appendLog(_ line: String) {
        logLines.append(line)
        fullLogText = logLines.joined(separator: "\n")
    }

    /// Writes the log to a file for sharing out of the app.
    private func fileSize(of url: URL?) -> Int64 {
        guard let url,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return 0 }
        return (attributes[.size] as? Int64) ?? 0
    }

    func exportLog() -> URL? {
        guard !fullLogText.isEmpty else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let url = Paths.logs.appendingPathComponent("sign-\(stamp).log")
        try? fullLogText.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

// MARK: - View

struct SignSheet: View {

    let item: LibraryItem
    let certificate: StoredCertificate
    let options: SigningOptions

    @EnvironmentObject private var certificates: CertificateStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var tweaks: TweakStore
    @EnvironmentObject private var radioactive: RadioactiveStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var job = SignJob()
    @State private var showingLog = false
    @State private var shareURL: URL?
    /// The loot box, when the ceremony is armed. Purely cosmetic: it opens
    /// after the signed app is already on disk and registered.
    @State private var unpacking = false
    /// The shooter, when the ceremony is armed. It gates the reported
    /// progress, never the work.
    @State private var shooting = false
    /// The review, when the ceremony is armed. It reads the finished job, so
    /// it can only appear once there is something to be rude about.
    @State private var reviewing = false

    /// The Tilted Signing Engine's monitor, live for the whole job when
    /// armed. See `SigningService.sign`'s `isCancelled` doc for what a trip
    /// during each stage actually does - it is not a lie about interrupting
    /// the zsign call, only about how soon after it the run gives up.
    @StateObject private var tilt = TiltReader()
    private let tiltCancelFlag = SignCancelFlag()
    @State private var tiltTripped = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                logView
            }
            .navigationTitle("Signing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(job.isRunning ? "Hide" : "Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !job.isRunning && !job.logLines.isEmpty {
                        Button {
                            shareURL = job.exportLog()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .task {
                guard job.state == .idle else { return }
                shooting = radioactive.isOn(.doomProgressBar)

                let tilting = radioactive.isOn(.tiltedSigning)
                if tilting { tilt.start() }
                defer { if tilting { tilt.stop() } }

                let payload = RadioactivePayload(
                    randomColors: radioactive.isOn(.randomColors),
                    injectedAds: radioactive.isOn(.injectedAds),
                    variableGravity: radioactive.isOn(.variableGravity))

                await job.run(item: item,
                              certificate: certificate,
                              options: options,
                              certificates: certificates,
                              library: library,
                              tweaks: tweaks,
                              tiltCancelFlag: tilting ? tiltCancelFlag : nil,
                              radioactivePayload: payload)
            }
            .onReceive(tilt.$degrees) { degrees in
                guard radioactive.isOn(.tiltedSigning), job.isRunning, !tiltTripped,
                      degrees > TiltedSigningRitual.limitDegrees
                else { return }
                tiltTripped = true
                tiltCancelFlag.trip()
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                job.appendLog("")
                job.appendLog("TILTED past \(Int(TiltedSigningRitual.limitDegrees))° - "
                             + "the payload will be dropped at the next checkpoint.")
            }
            .sheet(item: Binding(
                get: { shareURL.map(ShareItem.init) },
                set: { shareURL = $0?.url }
            )) { item in
                ShareSheet(items: [item.url])
            }
            .onReceive(job.$state) { state in
                guard case .succeeded(let summary) = state, !summary.wasDryRun else { return }
                // The review first, then the crate: being told the app is bad
                // and then made to unwrap it is the right order.
                if radioactive.isOn(.aiAppReview) {
                    reviewing = true
                } else if radioactive.isOn(.gachaUnpacking) {
                    unpacking = true
                }
            }
            .fullScreenCover(isPresented: $reviewing) {
                AppReviewScreen(subject: reviewSubject) {
                    reviewing = false
                    if radioactive.isOn(.gachaUnpacking) { unpacking = true }
                }
            }
            .fullScreenCover(isPresented: $unpacking) {
                GachaReveal(appName: item.displayName) { unpacking = false }
            }
            .fullScreenCover(isPresented: $shooting) {
                DoomProgressScreen(jobFraction: job.fraction,
                                   jobFinished: !job.isRunning && job.state != .idle) {
                    shooting = false
                }
            }
        }
        .interactiveDismissDisabled(job.isRunning)
    }

    /// Everything the reviewer is allowed to know, taken off the finished job.
    private var reviewSubject: ReviewSubject {
        let duration: TimeInterval
        if case .succeeded(let summary) = job.state { duration = summary.duration } else { duration = 0 }

        return ReviewSubject(
            name: item.displayName,
            bundleIdentifier: item.bundleIdentifier,
            sizeBytes: item.fileSize,
            frameworkCount: job.bundles.filter { $0.kind == .framework }.count,
            extensionCount: job.bundles.filter { $0.kind == .appExtension }.count,
            bundleCount: job.bundles.count,
            mutationCount: job.mutations.count,
            signSeconds: duration,
            version: item.version)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.headline)
                    Text(certificate.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                statusIcon
            }

            switch job.state {
            case .running, .idle:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: job.fraction)
                    HStack {
                        Text(job.stage.rawValue)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(job.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

            case .succeeded(let summary):
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.wasDryRun
                         ? "Dry run complete - nothing was signed."
                         : "Signed in \(String(format: "%.1f", summary.duration))s")
                        .font(.subheadline.weight(.medium))
                    Text("\(summary.bundleCount) bundle\(summary.bundleCount == 1 ? "" : "s"), "
                       + "\(summary.mutationCount) option\(summary.mutationCount == 1 ? "" : "s") applied")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .failed(let message):
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.state {
        case .idle, .running:
            ProgressView()
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.title2)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.title2)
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
                            .foregroundStyle(color(for: line))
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

    private func color(for line: String) -> Color {
        let lowered = line.lowercased()
        if lowered.contains("failed") || lowered.contains("error") { return .red }
        if lowered.hasPrefix("$")     { return .secondary }
        if lowered.hasPrefix("•")     { return .accentColor }
        return .primary
    }
}

// MARK: - Share

private struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
