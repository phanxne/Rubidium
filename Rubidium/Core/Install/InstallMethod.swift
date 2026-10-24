//
//  InstallMethod.swift
//  Rubidium
//
//  The two ways an install can reach the system installer, as Feather has them.
//
//  Fully Local serves the manifest and the IPA from this device over HTTPS, using
//  a certificate this device made for itself. Nothing leaves the device, and it needs that
//  certificate to be trusted by the phone.
//
//  Semi Local serves only the IPA from this device, over plain HTTP, and has an
//  HTTPS endpoint - one the person runs and sets in Settings - build the manifest
//  that points at it. iOS trusts the manifest because it comes from a real HTTPS
//  site with an ordinary certificate, so there is no certificate for the phone to
//  distrust. The prompt in this mode names the endpoint's host, because the
//  prompt names the host of the manifest.
//
//  What it costs is that the bundle identifier, name and version of the app
//  being installed, and this device's local address, are sent to that endpoint.
//  There is deliberately no default: nothing contacts any third party until one
//  is set. `Tools/manifest-endpoint` is a complete one.
//

import Foundation

enum InstallMethod: Int, CaseIterable, Identifiable {
    case fullyLocal = 0
    case semiLocal = 1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .fullyLocal: return "Fully Local"
        case .semiLocal: return "Semi Local"
        }
    }

    /// Read straight from `UserDefaults` because the coordinator, which acts on
    /// it, holds no `Preferences`.
    static let defaultsKey = "prefs.installMethod"

    static var current: InstallMethod {
        InstallMethod(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .fullyLocal
    }

    /// Use 127.0.0.1 for the IPA's address even when the device has a network
    /// one. Feather calls this "IP Fix". For when the network address does not
    /// loop back to this device - a VPN is the usual reason.
    static let loopbackKey = "prefs.installUsesLoopback"

    /// Where Semi Local gets its manifest from. No default.
    static let manifestEndpointKey = "prefs.manifestEndpoint"

    static var manifestEndpoint: URL? {
        endpoint(from: UserDefaults.standard.string(forKey: manifestEndpointKey))
    }

    /// An endpoint is an HTTPS address with a host: iOS refuses to fetch a
    /// manifest any other way, and finding that out from the install alert is
    /// the unhelpful way to learn it.
    static func endpoint(from text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static var usesLoopback: Bool {
        UserDefaults.standard.bool(forKey: loopbackKey)
    }
}

enum LocalAddress {

    /// The address the IPA is fetched from in Semi Local mode: this device's
    /// Wi-Fi (`en0`) or cellular (`pdp_ip0`) IPv4 address, as Feather picks it,
    /// or 127.0.0.1 when there is neither or when asked to.
    static func forInstall(loopbackOnly: Bool = InstallMethod.usesLoopback) -> String {
        guard !loopbackOnly else { return "127.0.0.1" }
        return networkAddress() ?? "127.0.0.1"
    }

    /// The host Fully Local is served from, and what was learned choosing it.
    struct HostChoice: Sendable {
        let host: String
        let notes: [String]
    }

    /// The host Fully Local is served from, and the one its certificate must name.
    ///
    /// This device's own `.local` name where one resolves to this device, because
    /// the system installer refuses a bare address; failing that its network
    /// address; and `localhost` only when there is no network at all.
    ///
    /// Asynchronous on purpose. Resolving a `.local` name goes through mDNS and
    /// can take seconds, and every caller of this is on the main actor - so the
    /// lookup runs elsewhere, is given two seconds, and its answer is kept for a
    /// minute so that opening a screen does not repeat it.
    static func chooseFullyLocalHost() async -> HostChoice {
        guard let address = networkAddress() else {
            return HostChoice(host: LocalCA.hostname,
                              notes: ["No network address; serving from localhost."])
        }
        if let cached = nameCache.value(for: address) { return cached }

        let choice: HostChoice = await withCheckedContinuation { continuation in
            let once = Once()
            DispatchQueue.global(qos: .userInitiated).async {
                let found = resolveDeviceName(address: address)
                once.run { continuation.resume(returning: found) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) {
                once.run {
                    continuation.resume(returning: HostChoice(
                        host: address,
                        notes: ["Device name lookup took over 2 s; using the address."]))
                }
            }
        }
        if choice.host != address { nameCache.store(choice, for: address) }
        return choice
    }

    /// Runs a closure once, however many times it is offered.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first { body() }
        }
    }

    private final class NameCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (address: String, choice: HostChoice, at: Date)?
        func value(for address: String) -> HostChoice? {
            lock.lock(); defer { lock.unlock() }
            guard let entry, entry.address == address,
                  Date().timeIntervalSince(entry.at) < 60 else { return nil }
            return entry.choice
        }
        func store(_ choice: HostChoice, for address: String) {
            lock.lock(); defer { lock.unlock() }
            entry = (address, choice, Date())
        }
    }
    private static let nameCache = NameCache()

    /// Names this device might answer to, most likely first.
    static func deviceNameCandidates() -> [String] {
        var names: [String] = [ProcessInfo.processInfo.hostName]
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            let host = String(cString: buffer)
            names.append(host.hasSuffix(".local") ? host : host + ".local")
        }
        var seen = Set<String>()
        return names.filter { name in
            name.hasSuffix(".local") && name != "localhost" && name.count > ".local".count
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
                && seen.insert(name).inserted
        }
    }

    /// A `.local` name of this device that resolves to `address`, else `address`.
    /// Blocking: call it off the main thread.
    static func resolveDeviceName(address: String) -> HostChoice {
        var notes: [String] = []
        let candidates = deviceNameCandidates()
        if candidates.isEmpty {
            notes.append("Device name: none usable (hostName=\(ProcessInfo.processInfo.hostName))")
        }
        for name in candidates {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                                 ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil,
                                 ai_addr: nil, ai_next: nil)
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(name, nil, &hints, &result)
            guard status == 0, let first = result else {
                notes.append("Device name \(name): does not resolve (\(String(cString: gai_strerror(status))))")
                continue
            }
            defer { freeaddrinfo(result) }
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            var seenAddresses: [String] = []
            while let entry = cursor?.pointee {
                defer { cursor = entry.ai_next }
                guard let sockaddr = entry.ai_addr else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sockaddr, entry.ai_addrlen, &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    seenAddresses.append(String(cString: host))
                }
            }
            if seenAddresses.contains(address) {
                notes.append("Device name \(name): resolves to this device (\(address))")
                return HostChoice(host: name, notes: notes)
            }
            notes.append("Device name \(name): resolves to \(seenAddresses.joined(separator: ", ")), not \(address)")
        }
        return HostChoice(host: address, notes: notes)
    }

    static func networkAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var found: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: entry.ifa_name)
            guard name == "en0" || name == "pdp_ip0" else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len),
                           &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                // Wi-Fi wins over cellular when both have one.
                if found == nil || name == "en0" { found = String(cString: host) }
            }
        }
        return found
    }
}
