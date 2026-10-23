//
//  LoopbackProbe.swift
//  Rubidium
//
//  Says which part of reaching this device's own loopback address fails.
//
//  Fully Local, and Semi Local with "Use 127.0.0.1", need the installer to open
//  a connection to 127.0.0.1 or ::1 on this phone. On at least one phone that
//  fails with "Network is down" (error 50), and one error for the whole path
//  cannot say whether the address is unreachable, the name resolves somewhere
//  else, or only Network.framework refuses it. So each link is tried alone:
//
//    - a plain BSD socket to 127.0.0.1 and to ::1, which sees the kernel
//      and nothing else;
//    - an NWConnection to the same literal addresses, which adds the system's
//      path evaluation;
//    - the name the installer would use, resolved and then connected.
//

import Foundation
import Network
import Darwin

enum LoopbackProbe {

    struct Step: Sendable {
        let title: String
        let detail: String
        let passed: Bool
    }

    /// Runs every step against a throwaway plain TCP listener on this device.
    ///
    /// `report` is called as each step finishes, so a screen showing the result can
    /// show what is known while a slow step is still waiting - which is when
    /// somebody most needs to see it.
    static func run(hostname: String, report: @Sendable (Step) -> Void = { _ in }) async -> [Step] {
        guard let listener = BSDListener() else {
            let failure = Step(title: "Loopback listener",
                               detail: "Could not open a listening socket (\(String(cString: strerror(errno)))).",
                               passed: false)
            report(failure)
            return [failure]
        }
        defer { listener.close() }

        var steps: [Step] = []
        func record(_ step: Step) {
            steps.append(step)
            report(step)
        }
        record(bsdConnect(family: AF_INET, label: "BSD socket → 127.0.0.1", port: listener.port4))
        if listener.port6 != 0 {
            record(bsdConnect(family: AF_INET6, label: "BSD socket → ::1", port: listener.port6))
        } else {
            record(Step(title: "BSD socket → ::1",
                        detail: "No IPv6 listener could be opened here.",
                        passed: false))
        }

        // The same listener and the same connect code as the first step, aimed at
        // this device's own network address instead. If this connects and
        // 127.0.0.1 does not, the listener and the code are fine and it is the
        // loopback route that is missing.
        if let own = LocalAddress.networkAddress() {
            record(bsdConnect(family: AF_INET, label: "BSD socket → \(own) (own network address)",
                              port: listener.port4, ipv4: own))
        }

        record(await networkConnect(host: "127.0.0.1", port: listener.port4,
                                    label: "Network.framework → 127.0.0.1"))
        if listener.port6 != 0 {
            record(await networkConnect(host: "::1", port: listener.port6,
                                        label: "Network.framework → ::1"))
        }

        if !hostname.isEmpty {
            let addresses = resolve(hostname)
            record(Step(title: "Resolve \(hostname)",
                        detail: addresses.isEmpty ? "No addresses." : addresses.joined(separator: ", "),
                        passed: !addresses.isEmpty))
            record(await networkConnect(host: hostname, port: listener.port4,
                                        label: "Network.framework → \(hostname)"))
        }
        return steps
    }

    // MARK: - BSD

    /// A connect that cannot hang: non-blocking, then a bounded wait for it to
    /// finish. A blocking connect to an address that swallows packets waits out
    /// TCP's own timeout, which is minutes - and "it never answered" is exactly
    /// the finding this exists to report.
    private static func bsdConnect(family: Int32, label: String, port: UInt16,
                                   ipv4: String = "127.0.0.1") -> Step {
        let descriptor = socket(family, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            return Step(title: label, detail: "socket(): \(String(cString: strerror(errno)))", passed: false)
        }
        defer { Darwin.close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

        let result: Int32
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            var target = in_addr()
            guard inet_pton(AF_INET, ipv4, &target) == 1 else {
                return Step(title: label, detail: "\(ipv4) is not an IPv4 address.", passed: false)
            }
            address.sin_addr = target
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }

        if result == 0 { return Step(title: label, detail: "Connected.", passed: true) }
        let immediate = errno
        guard immediate == EINPROGRESS else {
            return Step(title: label, detail: "errno \(immediate): \(String(cString: strerror(immediate)))", passed: false)
        }

        var watch = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&watch, 1, 3_000)
        if ready == 0 {
            return Step(title: label, detail: "No answer after 3 s - the connection is neither accepted nor refused.", passed: false)
        }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length)
        if failure == 0 { return Step(title: label, detail: "Connected.", passed: true) }
        return Step(title: label, detail: "errno \(failure): \(String(cString: strerror(failure)))", passed: false)
    }

    private final class BSDListener {
        let port4: UInt16
        let port6: UInt16
        private let descriptor4: Int32
        private let descriptor6: Int32

        init?(unused: Void = ()) {
            let four = socket(AF_INET, SOCK_STREAM, 0)
            guard four >= 0 else { return nil }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: INADDR_ANY)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(four, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, Darwin.listen(four, 4) == 0, let assigned = Self.port(of: four) else {
                Darwin.close(four)
                return nil
            }
            descriptor4 = four
            port4 = assigned

            var six: Int32 = -1
            var assigned6: UInt16 = 0
            let candidate = socket(AF_INET6, SOCK_STREAM, 0)
            if candidate >= 0 {
                var address6 = sockaddr_in6()
                address6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                address6.sin6_family = sa_family_t(AF_INET6)
                address6.sin6_addr = in6addr_any
                var only: Int32 = 1
                setsockopt(candidate, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
                let ok = withUnsafePointer(to: &address6) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(candidate, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
                if ok == 0, Darwin.listen(candidate, 4) == 0, let p = Self.port(of: candidate) {
                    six = candidate
                    assigned6 = p
                } else {
                    Darwin.close(candidate)
                }
            }
            descriptor6 = six
            port6 = assigned6
        }

        private static func port(of descriptor: Int32) -> UInt16? {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let result = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(descriptor, $0, &length)
                }
            }
            guard result == 0 else { return nil }
            if Int32(storage.ss_family) == AF_INET {
                return withUnsafePointer(to: &storage) {
                    $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
                }
            }
            return withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
            }
        }

        func close() {
            Darwin.close(descriptor4)
            if descriptor6 >= 0 { Darwin.close(descriptor6) }
        }
    }

    // MARK: - Network.framework

    private static func networkConnect(host: String, port: UInt16, label: String) async -> Step {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return Step(title: label, detail: "Bad port.", passed: false)
        }
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
            let lock = NSLock()
            var finished = false
            var waiting: String?

            func finish(_ step: Step) {
                lock.lock()
                let first = !finished
                finished = true
                lock.unlock()
                guard first else { return }
                connection.cancel()
                continuation.resume(returning: step)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Step(title: label, detail: "Connected.", passed: true))
                case .failed(let error):
                    finish(Step(title: label, detail: "Failed: \(error)", passed: false))
                case .waiting(let error):
                    lock.lock(); waiting = "\(error)"; lock.unlock()
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                lock.lock(); let reason = waiting; lock.unlock()
                finish(Step(title: label,
                            detail: reason.map { "No path after 5 s - \($0)" } ?? "Timed out after 5 s.",
                            passed: false))
            }
        }
    }

    // MARK: - Resolution

    private static func resolve(_ hostname: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(hostname, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(result) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
            cursor = current.pointee.ai_next
        }
        return addresses
    }
}
