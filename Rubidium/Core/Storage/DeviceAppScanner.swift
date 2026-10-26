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
import UIKit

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

    /// Reads what is installed through the Objective-C runtime, so nothing
    /// private is linked and a missing class degrades to `.unavailable`.
    ///
    /// Several routes are tried, because which of them iOS leaves open to a
    /// sideloaded app varies by version: the full lists first, then one-by-one
    /// lookups of identifiers already known (the sources' catalogue and what
    /// Rubidium installed). Every route's outcome goes into `trace`.
    static func scan(candidates: [String] = [], trace: inout [String]) -> Result {
        var found: [String: DeviceApp] = [:]

        let workspace = workspaceObject()
        trace.append("workspace: \(workspace == nil ? "missing" : "ok")")

        if let workspace {
            for name in ["allInstalledApplications", "allApplications"] {
                let selector = NSSelectorFromString(name)
                guard workspace.responds(to: selector) else {
                    trace.append("\(name): not implemented"); continue
                }
                let list = workspace.perform(selector)?.takeUnretainedValue() as? [NSObject]
                trace.append("\(name): \(list.map { "\($0.count) apps" } ?? "nil")")
                for app in (list ?? []).compactMap(app(from:)) { found[app.bundleIdentifier] = app }
            }
        }

        if found.isEmpty {
            var viaProxy = 0, viaBundleProxy = 0, viaInstalled = 0
            let installedCheck = workspace.flatMap(installedChecker(on:))
            for identifier in candidates {
                if let app = lookup(identifier, className: "LSApplicationProxy",
                                    selector: "applicationProxyForIdentifier:") {
                    found[identifier] = app; viaProxy += 1
                } else if let app = lookup(identifier, className: "LSBundleProxy",
                                           selector: "bundleProxyForIdentifier:") {
                    found[identifier] = app; viaBundleProxy += 1
                } else if let installedCheck, installedCheck(identifier) {
                    found[identifier] = DeviceApp(bundleIdentifier: identifier, name: identifier,
                                                  version: nil, applicationType: "User",
                                                  signerIdentity: nil)
                    viaInstalled += 1
                }
            }
            trace.append("lookups over \(candidates.count) ids: proxy \(viaProxy), "
                       + "bundleProxy \(viaBundleProxy), applicationIsInstalled \(viaInstalled)")
        }

        trace.append("result: \(found.count) apps")
        return found.isEmpty ? .unavailable : .apps(Array(found.values))
    }

    private static func workspaceObject() -> NSObject? {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              workspaceClass.responds(to: NSSelectorFromString("defaultWorkspace"))
        else { return nil }
        return workspaceClass.perform(NSSelectorFromString("defaultWorkspace"))?
            .takeUnretainedValue() as? NSObject
    }

    /// `applicationIsInstalled:` returns a BOOL, which `perform` cannot carry,
    /// so it is called through its implementation.
    private static func installedChecker(on workspace: NSObject) -> ((String) -> Bool)? {
        let selector = NSSelectorFromString("applicationIsInstalled:")
        guard workspace.responds(to: selector) else { return nil }
        typealias Function = @convention(c) (AnyObject, Selector, NSString) -> Bool
        let implementation = unsafeBitCast(workspace.method(for: selector), to: Function.self)
        return { implementation(workspace, selector, $0 as NSString) }
    }

    private static func lookup(_ identifier: String, className: String, selector name: String) -> DeviceApp? {
        guard let proxyClass = NSClassFromString(className) as? NSObject.Type else { return nil }
        let selector = NSSelectorFromString(name)
        guard proxyClass.responds(to: selector),
              let proxy = proxyClass.perform(selector, with: identifier)?
                  .takeUnretainedValue() as? NSObject
        else { return nil }
        // A proxy comes back for any identifier; an installed app has a bundle
        // on disk and a type.
        guard let url = proxy.responds(to: NSSelectorFromString("bundleURL"))
                  ? proxy.value(forKey: "bundleURL") as? URL : nil,
              !url.path.isEmpty,
              let found = app(from: proxy), !found.applicationType.isEmpty
        else { return nil }
        return found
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
    func refresh(reconciling installed: InstalledStore, candidates: [String] = []) {
        let known = Array(Set(candidates + installed.apps.map(\.bundleIdentifier)))
        Task { @MainActor in
            var (result, trace) = await Task.detached(priority: .utility) { () -> (DeviceAppScanner.Result, [String]) in
                var trace: [String] = []
                let result = DeviceAppScanner.scan(candidates: known, trace: &trace)
                return (result, trace)
            }.value
            let markers = checkMarkers(of: installed, trace: &trace)
            Self.writeTrace(trace)
            apply(result, to: installed)
            if let markers {
                installed.reconcile(markersPresent: markers)
                if status != .available { status = .available }
            }
        }
    }

    /// Asks iOS, for each app signed with a marker, whether its scheme opens.
    /// Nil when no app has a marker yet, so there is nothing to learn.
    private func checkMarkers(of installed: InstalledStore, trace: inout [String]) -> Set<String>? {
        var checked = 0
        var present = Set<String>()
        for app in installed.apps {
            guard let slot = DetectionMarker.assignedSlot(for: app.bundleIdentifier),
                  let url = URL(string: "\(DetectionMarker.scheme(forSlot: slot))://") else { continue }
            checked += 1
            if UIApplication.shared.canOpenURL(url) { present.insert(app.bundleIdentifier) }
        }
        trace.append("markers: \(present.count) of \(checked) apps answered")
        return checked > 0 ? present : nil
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

    /// Kept in Settings › Signing Logs, where the other technical logs are, so
    /// a scan that finds nothing can be explained afterwards.
    private static func writeTrace(_ lines: [String]) {
        let text = ([Date().formatted(date: .abbreviated, time: .standard)] + lines).joined(separator: "\n")
        try? text.write(to: Paths.logs.appendingPathComponent("device-app-scan.log"),
                        atomically: true, encoding: .utf8)
    }
}
