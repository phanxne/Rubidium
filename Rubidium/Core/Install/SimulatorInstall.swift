//
//  SimulatorInstall.swift
//  Rubidium
//
//  The install handoff, as it runs in the iOS Simulator.
//
//  The simulator has no itms-services installer, so the real handoff cannot
//  happen there. What it can do is everything else: sign exactly as on a
//  phone, then give the signed IPA to `Tools/sim-installd`, a small daemon on
//  the Mac. That daemon runs the checks installd runs on a device (signature,
//  entitlements, embedded profile, application identifier, expiry, and
//  whether a target device's UDID is provisioned), then rewrites the binary
//  for the simulator and installs it with `simctl`, so the app appears on the
//  simulator's home screen and launches.
//
//  The exchange is a directory on the Mac, which a simulator process can
//  reach directly: this side writes `<id>/app.ipa` and `<id>/request.json`,
//  the daemon writes `<id>/result.json` with its verdict and log.
//

#if targetEnvironment(simulator)

import Foundation

enum SimulatorInstall {

    struct Request: Codable {
        let id: String
        let bundleIdentifier: String
        let version: String
        let title: String
        /// Which simulator to install on: the one this app is running in.
        let simulatorUDID: String?
        let created: Date
    }

    struct Result: Codable {
        let ok: Bool
        let message: String
        let log: [String]
    }

    enum Failure: LocalizedError {
        case noHost
        case daemonNotRunning(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .noHost:
                return "The simulator did not say where the Mac's home folder is."
            case .daemonNotRunning(let folder):
                return "sim-installd is not running on the Mac. Start it with "
                     + "Tools/sim-installd/sim-installd.py (it watches \(folder))."
            case .timedOut:
                return "sim-installd took the IPA but did not answer within two minutes."
            }
        }
    }

    /// Where requests go, on the Mac.
    static var inbox: URL? {
        guard let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] else { return nil }
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/Rubidium/sim-installd", isDirectory: true)
    }

    /// Hands the IPA to the daemon and waits for its verdict.
    static func install(ipa: URL,
                        bundleIdentifier: String,
                        version: String,
                        title: String,
                        log: @escaping @MainActor (String) -> Void) async throws -> Result {
        guard let inbox else { throw Failure.noHost }

        // The daemon touches this file every few seconds while it runs, so a
        // stale or missing heartbeat means nobody would ever pick the request up.
        let heartbeat = inbox.appendingPathComponent("heartbeat")
        let beat = (try? FileManager.default.attributesOfItem(atPath: heartbeat.path))?[.modificationDate] as? Date
        guard let beat, Date().timeIntervalSince(beat) < 15 else {
            throw Failure.daemonNotRunning(inbox.path)
        }

        let id = UUID().uuidString
        let folder = inbox.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ipa, to: folder.appendingPathComponent("app.ipa"))

        let request = Request(id: id, bundleIdentifier: bundleIdentifier,
                              version: version, title: title,
                              simulatorUDID: ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
                              created: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Written last, and atomically: its presence is what tells the daemon
        // the IPA is complete.
        try encoder.encode(request).write(to: folder.appendingPathComponent("request.json"),
                                          options: .atomic)
        await log("Handed \(ipa.lastPathComponent) to sim-installd.")

        let resultURL = folder.appendingPathComponent("result.json")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if let data = try? Data(contentsOf: resultURL),
               let result = try? JSONDecoder().decode(Result.self, from: data) {
                return result
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        throw Failure.timedOut
    }
}

#endif
