//
//  DeviceAppScanner.swift
//  Rubidium
//
//  Asks iOS which apps are actually installed, instead of inferring it from
//  what Rubidium handed to the installer.
//
//  There is no public API for this. LaunchServices' `LSApplicationWorkspace`
//  has the list, but it is private, and whether a sandboxed app is let read
//  it depends on the iOS version and how the app was signed. So the scan is
//  best-effort and says plainly when it could not run: `Result.unavailable`
//  must never be read as "nothing is installed", or one denied call would
//  wipe the Installed list.
//

import Combine
import Foundation

/// One app as LaunchServices reports it.
struct DeviceApp: Identifiable, Equatable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    let name: String
    let version: String?
    /// "User" for anything the user installed, "System" for Apple's own.
    let applicationType: String
    /// The signing identity on the main executable, when LaunchServices says.
    let signerIdentity: String?

    /// A user app that did not come through the App Store or TestFlight.
    var isSideloaded: Bool {
        guard applicationType == "User" else { return false }
        guard let signer = signerIdentity, !signer.isEmpty else { return false }
        return !signer.hasPrefix("Apple iPhone OS Application Signing")
    }
}

enum DeviceAppScanner {

    enum Result: Equatable {
        case apps([DeviceApp])
        /// The private API is missing or refused. Nothing is known.
        case unavailable
    }

    /// Reads the list through the Objective-C runtime, so nothing private is
    /// linked and a missing class degrades to `.unavailable`.
    static func scan() -> Result {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              workspaceClass.responds(to: NSSelectorFromString("defaultWorkspace")),
              let workspace = workspaceClass
                  .perform(NSSelectorFromString("defaultWorkspace"))?
                  .takeUnretainedValue() as? NSObject
        else { return .unavailable }

        let selector = NSSelectorFromString("allInstalledApplications")
        guard workspace.responds(to: selector),
              let list = workspace.perform(selector)?.takeUnretainedValue() as? [NSObject],
              !list.isEmpty
        else { return .unavailable }

        let apps = list.compactMap(app(from:))
        // A list with no Rubidium in it is a list we are not allowed to see in
        // full, whatever it contains.
        guard let own = Bundle.main.bundleIdentifier,
              apps.contains(where: { $0.bundleIdentifier == own })
        else { return .unavailable }
        return .apps(apps)
    }

    private static func string(_ object: NSObject, _ key: String) -> String? {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        return object.value(forKey: key) as? String
    }

    private static func app(from proxy: NSObject) -> DeviceApp? {
        guard let identifier = string(proxy, "bundleIdentifier"), !identifier.isEmpty else { return nil }
        return DeviceApp(bundleIdentifier: identifier,
                         name: string(proxy, "localizedName") ?? identifier,
                         version: string(proxy, "shortVersionString"),
                         applicationType: string(proxy, "applicationType") ?? "",
                         signerIdentity: string(proxy, "signerIdentity"))
    }
}

/// The scan's result, published for the Installed tab.
@MainActor
final class DeviceAppsStore: ObservableObject {

    enum Status: Equatable { case unknown, available, unavailable }

    @Published private(set) var status: Status = .unknown
    @Published private(set) var sideloaded: [DeviceApp] = []

    private var all: [DeviceApp] = []

    /// Scans off the main thread and reconciles Rubidium's records with it.
    func refresh(reconciling installed: InstalledStore) {
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { DeviceAppScanner.scan() }.value
            apply(result, to: installed)
        }
    }

    func apply(_ result: DeviceAppScanner.Result, to installed: InstalledStore) {
        switch result {
        case .unavailable:
            status = .unavailable
            sideloaded = []
        case .apps(let apps):
            status = .available
            all = apps
            installed.reconcile(with: apps)
            let known = Set(installed.apps.map(\.bundleIdentifier))
            sideloaded = apps
                .filter { $0.isSideloaded && !known.contains($0.bundleIdentifier)
                          && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
}
