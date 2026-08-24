//
//  AudioRituals.swift
//  Crucible
//
//  The two rituals that listen: screaming, and being nice about Crucible.
//
//  Both promise that nothing leaves the device, so both have to keep that
//  promise rather than assert it. The scream ritual never transcribes at all -
//  it only measures loudness off a live audio tap and throws every buffer
//  away. Praise To Use uses Speech, with `requiresOnDeviceRecognition` forced
//  on; where a device cannot do on-device recognition the ritual says so and
//  offers to skip rather than quietly falling back to Apple's servers.
//

import AVFoundation
import Speech
import SwiftUI

// MARK: - Loudness

/// Live input level, in dBFS, off an AVAudioEngine tap. Buffers are measured
/// and discarded; nothing is recorded, buffered or written anywhere.
@MainActor
final class LoudnessReader: ObservableObject {

    enum Permission { case unknown, granted, denied }

    @Published private(set) var permission: Permission = .unknown
    /// Roughly -60 (silence) to 0 (clipping).
    @Published private(set) var decibels: Double = -60
    @Published private(set) var failure: String?

    private let engine = AVAudioEngine()
    private var running = false

    func start() {
        guard !running else { return }

        requestPermission { [weak self] granted in
            guard let self else { return }
            self.permission = granted ? .granted : .denied
            guard granted else { return }
            self.beginTap()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false,
                                                       options: .notifyOthersOnDeactivation)
    }

    private func requestPermission(_ completion: @escaping (Bool) -> Void) {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: completion(true)
        case .denied:  completion(false)
        default:
            session.requestRecordPermission { granted in
                Task { @MainActor in completion(granted) }
            }
        }
    }

    private func beginTap() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true)

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)

            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                let level = Self.decibels(of: buffer)
                Task { @MainActor in self?.decibels = level }
            }

            engine.prepare()
            try engine.start()
            running = true
        } catch {
            failure = error.localizedDescription
        }
    }

    /// RMS of the first channel, in dBFS. Silence floors at -60 rather than
    /// running off to negative infinity.
    nonisolated private static func decibels(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0] else { return -60 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return -60 }

        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }

        let rms = (sum / Float(count)).squareRoot()
        guard rms > 0 else { return -60 }
        return max(-60, Double(20 * log10(rms)))
    }
}

// MARK: - Scream Signer

struct ScreamRitual: View {

    let onPass: () -> Void

    /// Below this it is talking, not screaming.
    private static let threshold: Double = -18
    private static let requiredSeconds = 3.0

    @StateObject private var loudness = LoudnessReader()
    @State private var accumulated = 0.0
    @State private var didPass = false

    private let tick = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        RitualScaffold(feature: .screamSigner,
                       headline: "Scream",
                       explanation: "The bar fills while you are loud, and only while you are "
                                  + "loud. Louder fills it faster. Nothing is recorded - the "
                                  + "level is measured and the audio is thrown away.") {
            VStack(spacing: 14) {
                ProgressView(value: min(accumulated / Self.requiredSeconds, 1))
                    .tint(.yellow)

                Text(meterLabel)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(isLoud ? .primary : .secondary)

                LevelMeter(decibels: loudness.decibels, threshold: Self.threshold)
                    .frame(height: 8)

                if loudness.permission == .denied {
                    VStack(spacing: 8) {
                        Text("Microphone access is off, so there is nothing to measure.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Skip", action: pass).buttonStyle(.bordered)
                    }
                } else if let failure = loudness.failure {
                    VStack(spacing: 8) {
                        Text(failure)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                        Button("Skip", action: pass).buttonStyle(.bordered)
                    }
                }
            }
        }
        .onAppear { loudness.start() }
        .onDisappear { loudness.stop() }
        .onReceive(tick) { _ in advance() }
    }

    private var isLoud: Bool { loudness.decibels >= Self.threshold }

    private var meterLabel: String {
        if accumulated <= 0 { return "Waiting" }
        return String(format: "%.1fs of %.0fs", accumulated, Self.requiredSeconds)
    }

    private func advance() {
        guard !didPass, loudness.permission == .granted else { return }

        if isLoud {
            // Above the threshold the bar fills at 1x, and up to 3x as the
            // level approaches clipping. Screaming really is faster.
            let over = (loudness.decibels - Self.threshold) / (0 - Self.threshold)
            accumulated += 0.1 * (1 + 2 * min(max(over, 0), 1))
        } else {
            // No grace here, unlike shaking: a scream that stops is a breath,
            // and a breath is not a scream.
            accumulated = max(0, accumulated - 0.15)
        }

        if accumulated >= Self.requiredSeconds { pass() }
    }

    private func pass() {
        guard !didPass else { return }
        didPass = true
        loudness.stop()
        onPass()
    }
}

/// A simple level bar with the threshold marked, so it is obvious how far off
/// loud enough you are.
private struct LevelMeter: View {

    let decibels: Double
    let threshold: Double

    var body: some View {
        GeometryReader { geo in
            let filled = (decibels + 60) / 60
            let mark = (threshold + 60) / 60

            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(decibels >= threshold ? Color.yellow : Color.secondary)
                    .frame(width: geo.size.width * min(max(filled, 0), 1))
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2)
                    .offset(x: geo.size.width * mark)
            }
        }
    }
}

// MARK: - Praise To Use

/// Say something nice, out loud, and be believed by a word list.
struct PraiseRitual: View {

    let onPass: () -> Void

    /// What counts as nice. Deliberately short and visible in the UI - a
    /// judgement you cannot see the rules for is not a joke, it is a wall.
    private static let kindWords = [
        "good", "great", "love", "lovely", "nice", "brilliant", "excellent",
        "beautiful", "wonderful", "best", "amazing", "clever", "elegant",
        "thank", "thanks", "grateful", "appreciate", "impressive", "solid",
    ]

    @StateObject private var listener = PraiseListener()
    @State private var didPass = false
    /// Nothing is requested until this is tapped. See `warning` for why the
    /// order matters.
    @State private var started = false

    var body: some View {
        if started { listening } else { warning }
    }

    /// Shown before the permission is requested.
    ///
    /// iOS puts its own fixed sentence at the top of the speech prompt - that
    /// speech data will be sent to Apple - and that sentence cannot be
    /// changed or suppressed by the app, even when the app forces on-device
    /// recognition. Left unexplained, the user reads Apple's line and this
    /// ritual's usage string contradicting each other and has no way to tell
    /// which is true. So the explanation goes first, and the prompt second.
    private var warning: some View {
        RitualScaffold(feature: .praiseToUse,
                       headline: "Before the prompt",
                       explanation: "iOS is about to say speech data will be sent to Apple. "
                                  + "That is its standard wording for this permission and no "
                                  + "app can change it.\n\nCrucible sets on-device recognition "
                                  + "as a requirement, not a preference: if this device cannot "
                                  + "do it locally, the ritual says so and lets you skip rather "
                                  + "than sending anything.") {
            VStack(spacing: 12) {
                Button("Continue") { started = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Skip", action: pass)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var listening: some View {
        RitualScaffold(feature: .praiseToUse,
                       headline: "Say something nice",
                       explanation: "Out loud, about Crucible. Recognition runs on the device "
                                  + "only; the transcript is matched against a short word list "
                                  + "and then discarded.") {
            VStack(spacing: 14) {
                Text(listener.transcript.isEmpty ? "Listening…" : listener.transcript)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(listener.transcript.isEmpty ? .secondary : .primary)

                Text("Words that count: " + Self.kindWords.prefix(6).joined(separator: ", ") + "…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)

                if let problem = listener.problem {
                    VStack(spacing: 8) {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Skip", action: pass).buttonStyle(.bordered)
                    }
                }
            }
        }
        .onAppear { listener.start() }
        .onDisappear { listener.stop() }
        .onChange(of: listener.transcript) { transcript in
            let lowered = transcript.lowercased()
            if Self.kindWords.contains(where: lowered.contains) { pass() }
        }
    }

    private func pass() {
        guard !didPass else { return }
        didPass = true
        listener.stop()
        onPass()
    }
}

/// On-device speech recognition, or nothing.
@MainActor
final class PraiseListener: ObservableObject {

    @Published private(set) var transcript = ""
    /// Set when the ritual cannot run: no permission, or no on-device model.
    @Published private(set) var problem: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.problem = "Speech recognition is off, so nothing can judge you."
                    return
                }
                self.begin()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false,
                                                       options: .notifyOthersOnDeactivation)
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            problem = "No speech recogniser available for this locale."
            return
        }

        // The blurb promises nothing leaves the device, so this is a hard
        // requirement rather than a preference. Without it, Speech would
        // happily stream the audio to Apple.
        guard recognizer.supportsOnDeviceRecognition else {
            problem = "This device cannot recognise speech without sending audio to Apple, "
                    + "which this ritual will not do."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.request = request

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true)

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            engine.prepare()
            try engine.start()
        } catch {
            problem = error.localizedDescription
            return
        }

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                if let result {
                    self?.transcript = result.bestTranscription.formattedString
                } else if error != nil, self?.transcript.isEmpty == true {
                    self?.problem = "Recognition stopped before it heard anything."
                }
            }
        }
    }
}
