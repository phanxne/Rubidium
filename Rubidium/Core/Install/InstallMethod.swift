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
//  Semi Local serves only the IPA from this device, over plain HTTP, and has a
//  public service - api.palera.in - build the manifest that points at it. iOS
//  trusts the manifest because it comes from a real HTTPS site with an ordinary
//  certificate, so there is no certificate for the phone to distrust. That is
//  why it is the mode that works on a phone where the first one does not, and why
//  iOS's install prompt in this mode reads "api.palera.in would like to install":
//  the prompt names the host of the manifest.
//
//  What it costs is that the bundle identifier, name and version of the app
//  being installed, and this device's local address, are sent to that service.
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

    /// The host Fully Local is served from, and the one its certificate must name.
    ///
    /// `localhost` where loopback works, which needs no network at all. On a phone
    /// whose loopback does not answer (error 50, "Network is down") it is the
    /// device's own network address instead: still entirely on the device, still
    /// without any outside server, but needing a Wi-Fi or cellular address to exist.
    static func fullyLocalHost(loopbackOnly: Bool = InstallMethod.usesLoopback,
                               note: (String) -> Void = { _ in }) -> String {
        guard !loopbackOnly else { return LocalCA.hostname }
        return deviceLocalName(note: note) ?? networkAddress() ?? LocalCA.hostname
    }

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

    /// A `.local` name of this device that resolves to the device's own network
    /// address, with every name tried reported through `note`.
    ///
    /// The system installer refuses a bare address even when the phone itself
    /// reaches it (Safari loads the same URL), so Fully Local prefers a name.
    /// Only one that demonstrably resolves here is used.
    static func deviceLocalName(note: (String) -> Void = { _ in }) -> String? {
        guard let address = networkAddress() else { note("Device name: no network address"); return nil }
        let candidates = deviceNameCandidates()
        if candidates.isEmpty {
            note("Device name: none usable (hostName=\(ProcessInfo.processInfo.hostName))")
            return nil
        }
        for name in candidates {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                                 ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil,
                                 ai_addr: nil, ai_next: nil)
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(name, nil, &hints, &result)
            guard status == 0, let first = result else {
                note("Device name \(name): does not resolve (\(String(cString: gai_strerror(status))))")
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
                note("Device name \(name): resolves to this device (\(address))")
                return name
            }
            note("Device name \(name): resolves to \(seenAddresses.joined(separator: ", ")), not \(address)")
        }
        return nil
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
