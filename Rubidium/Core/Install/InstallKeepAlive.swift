//
//  InstallKeepAlive.swift
//  Rubidium
//
//  Keeps the app running while iOS installs it.
//
//  The install server lives inside this app, and the installer is a different
//  process: the moment `UIApplication.open` hands it the manifest, this app is
//  backgrounded behind the install prompt. A background task buys about thirty
//  seconds before the system suspends the process - which stops the server
//  answering mid-download, and the installer then reports a failure with no
//  detail.
//
//  Feather holds the process open the other way: it plays silence. An app that
//  is playing audio is not suspended, so the server keeps answering for as long
//  as the install takes. The audio is a stream of zeros mixed with whatever the
//  user is already listening to, and it stops the moment the install ends.
//
//  Needs `audio` in UIBackgroundModes, and the session has to be started while
//  the app is still in the foreground - which is why the coordinator starts it
//  just before the handoff, not after.
//

import AVFoundation

@MainActor
final class InstallKeepAlive {

    static let shared = InstallKeepAlive()

    private let engine = AVAudioEngine()
    private var isRunning = false

    /// Attached once. Attaching a fresh node on every start would pile nodes
    /// onto the shared engine, since `stop()` leaves the graph in place.
    private lazy var silence: AVAudioSourceNode = {
        let node = AVAudioSourceNode { _, _, _, audioBufferList -> OSStatus in
            for buffer in UnsafeMutableAudioBufferListPointer(audioBufferList) {
                memset(buffer.mData, 0, Int(buffer.mDataByteSize))
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        return node
    }()

    private init() {}

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // Mixing, so this never pauses or ducks somebody's music.
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)

            _ = silence
            try engine.start()
            isRunning = true
        } catch {
            // Not fatal: the install can still work inside the background
            // task's window. It is the long ones that lose.
            isRunning = false
            // Do not leave the session active and on `.playback` after a failed start.
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isRunning = false
    }
}
