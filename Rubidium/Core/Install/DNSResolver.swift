//
//  DNSResolver.swift
//  Rubidium
//
//  Resolves a hostname to its addresses.
//
//  Exists for one diagnostic: the configured domain must resolve to 127.0.0.1,
//  and when it does not the install fails with a generic "Unable to Install"
//  that names no cause. Resolving explicitly turns that into a sentence the
//  user can act on.
//

import Foundation

enum DNSResolver {

    struct Resolution {
        let hostname: String
        let addresses: [String]

        var resolvesToLoopback: Bool {
            addresses.contains { $0 == "127.0.0.1" || $0 == "::1" }
        }

        /// Addresses that are not loopback - the sign of a domain whose A
        /// record was never pointed at 127.0.0.1, or of DNS rebinding
        /// protection rewriting the answer.
        var nonLoopbackAddresses: [String] {
            addresses.filter { $0 != "127.0.0.1" && $0 != "::1" }
        }
    }

    enum ResolverError: LocalizedError {
        case failed(hostname: String, code: Int32)
        case noAddresses(hostname: String)

        var errorDescription: String? {
            switch self {
            case .failed(let hostname, let code):
                let reason = String(cString: gai_strerror(code))
                return "\(hostname) could not be resolved: \(reason)"
            case .noAddresses(let hostname):
                return "\(hostname) resolved to no addresses."
            }
        }
    }

    /// Blocking DNS lookup. Call off the main thread.
    static func resolve(hostname: String) throws -> Resolution {
        var hints = addrinfo(ai_flags: 0,
                             ai_family: AF_UNSPEC,
                             ai_socktype: SOCK_STREAM,
                             ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0,
                             ai_canonname: nil,
                             ai_addr: nil,
                             ai_next: nil)

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(hostname, nil, &hints, &result)

        guard status == 0, let head = result else {
            throw ResolverError.failed(hostname: hostname, code: status)
        }
        defer { freeaddrinfo(head) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head

        while let node = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let nameInfoStatus = getnameinfo(node.pointee.ai_addr,
                                             node.pointee.ai_addrlen,
                                             &buffer,
                                             socklen_t(buffer.count),
                                             nil,
                                             0,
                                             NI_NUMERICHOST)
            if nameInfoStatus == 0 {
                let address = String(cString: buffer)
                if !addresses.contains(address) { addresses.append(address) }
            }
            cursor = node.pointee.ai_next
        }

        guard !addresses.isEmpty else {
            throw ResolverError.noAddresses(hostname: hostname)
        }

        return Resolution(hostname: hostname, addresses: addresses)
    }

    /// Async wrapper so callers do not block a cooperative thread on DNS.
    static func resolveAsync(hostname: String) async throws -> Resolution {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try resolve(hostname: hostname))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Saying what is wrong

extension DNSResolver {

    /// What is wrong with how `hostname` resolved, in words somebody can act on,
    /// or nil when it points at this device as it has to.
    ///
    /// The install server listens on loopback and the installer reaches it
    /// through a public hostname whose record is 127.0.0.1. Anything that
    /// changes that answer - a VPN with its own DNS, a content blocker, a router
    /// or resolver with DNS-rebinding protection - leaves iOS talking to the
    /// wrong place, and the failure looks like a certificate problem because
    /// the handshake is what fails. Naming the real cause is the difference
    /// between a person fixing their network and a person reinstalling
    /// certificates that were never the trouble.
    static func problem(hostname: String, resolution: Result<Resolution, Error>) -> String? {
        switch resolution {
        case .failure(let error):
            return "\(error.localizedDescription).\n\n"
                 + "Rubidium installs by having iOS connect back to this phone through "
                 + "\(hostname), so that name has to resolve. A VPN, a private DNS profile, "
                 + "a content blocker or iCloud Private Relay is the usual reason it does not. "
                 + "Turn those off, or try another network, and install again."

        case .success(let result) where result.resolvesToLoopback:
            return nil

        case .success(let result):
            let answered = result.addresses.isEmpty ? "nothing" : result.addresses.joined(separator: ", ")
            return "\(hostname) resolved to \(answered) instead of 127.0.0.1, so iOS would "
                 + "connect to the wrong place and the install could not start.\n\n"
                 + "That is what DNS-rebinding protection does: some routers, ad blockers and "
                 + "DNS services refuse any answer that points at a private address. Turn it "
                 + "off for this name, switch to another network (cellular works), or change "
                 + "the DNS service, and install again."
        }
    }
}

