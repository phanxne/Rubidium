//
//  BackloopProvisioner.swift
//  Crucible
//
//  One-tap setup for the install server's TLS certificate.
//
//  itms-services is handled by iOS's own installer, which requires HTTPS from a
//  certificate the system root store already trusts. Historically that meant the
//  user had to own a domain, point its A record at 127.0.0.1, and renew a
//  certificate for it every 90 days - a wall that stopped most people before
//  their first install.
//
//  backloop.dev removes the wall. It is a public service that publishes a real
//  Let's Encrypt certificate for `*.backloop.dev` together with its private key,
//  and points every subdomain's A record at 127.0.0.1. Fetching that pair gives
//  the local server a genuinely trusted identity for a hostname that resolves
//  straight back to this device, with nothing for the user to own or configure.
//  This is the same arrangement Feather uses.
//
//  The private key being public is the point, not an oversight: possessing it
//  only lets someone serve `*.backloop.dev`, and that name resolves to loopback,
//  so the only thing it can impersonate is a server on the attacker's own
//  device. Nothing about the *signed app* depends on this key - it protects the
//  transfer from Crucible to the iOS installer across localhost, and no further.
//  Anyone who would rather not rely on a shared key can still import their own
//  certificate in Settings > Installation, which takes precedence.
//

import Foundation

enum BackloopError: LocalizedError {
    case downloadFailed(String)
    case malformedResponse
    case conversionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let detail):
            return "Could not reach backloop.dev: \(detail)"
        case .malformedResponse:
            return "backloop.dev returned something that is not a certificate. "
                 + "The service may have changed; import your own .p12 instead."
        case .conversionFailed(let code):
            let detail = String(cString: crucible_zsign_error_string(code))
            return "The downloaded certificate could not be prepared: \(detail)."
        }
    }
}

/// The certificate and key backloop.dev publishes, packed for `SecPKCS12Import`.
struct BackloopIdentity: Sendable {
    let p12Data: Data
    let password: String
    /// Concrete subdomain to serve on. The certificate is a wildcard, which
    /// needs a real label in front of it to match.
    let hostname: String
    /// When the leaf expires, so the caller knows when to re-fetch.
    let expiresAt: Date?
}

enum BackloopProvisioner {

    /// Any label works - the wildcard covers all of them and they all resolve to
    /// 127.0.0.1. A fixed one keeps the hostname stable across re-provisions,
    /// which matters because iOS caches DNS.
    static let hostname = "crucible.backloop.dev"

    private static let base = "https://backloop.dev/"

    /// The key is published in two halves. backloop.dev split it in December
    /// 2024 after an automated secret scanner found the single-file version and
    /// had the certificate revoked; joining them here is what the service
    /// documents, not a workaround.
    private static let keyParts = ["backloop.dev-key.part1.pem",
                                   "backloop.dev-key.part2.pem"]
    private static let certPath = "backloop.dev-cert.crt"
    private static let caPath   = "backloop.dev-ca.crt"

    /// Downloads the current certificate and packs it into a p12.
    static func fetch() async throws -> BackloopIdentity {
        async let certText = text(certPath)
        async let caText   = optionalText(caPath)
        async let part1    = text(keyParts[0])
        async let part2    = text(keyParts[1])

        let certificate = try await certText
        let key = try await part1 + part2
        let chain = await caText

        guard certificate.contains("-----BEGIN CERTIFICATE-----"),
              key.contains("-----BEGIN") else {
            throw BackloopError.malformedResponse
        }

        // A password is pointless for a key that is already public, but
        // SecPKCS12Import is markedly less reliable with an empty one, so the
        // bundle gets a fixed passphrase that never leaves this device.
        let password = "crucible"
        let p12 = try packPKCS12(certificate: certificate,
                                 key: key,
                                 chain: chain,
                                 password: password)

        return BackloopIdentity(p12Data: p12,
                                password: password,
                                hostname: hostname,
                                expiresAt: expiry(ofPEMCertificate: certificate))
    }

    // MARK: Downloading

    private static func text(_ path: String) async throws -> String {
        guard let url = URL(string: base + path) else {
            throw BackloopError.malformedResponse
        }

        var request = URLRequest(url: url)
        // The published files rotate roughly weekly; a cached copy would keep
        // serving an expired certificate long after the fix was published.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw BackloopError.downloadFailed("HTTP \(http.statusCode) for \(path)")
            }
            guard let string = String(data: data, encoding: .utf8) else {
                throw BackloopError.malformedResponse
            }
            return string
        } catch let error as BackloopError {
            throw error
        } catch {
            throw BackloopError.downloadFailed(error.localizedDescription)
        }
    }

    /// The intermediate chain improves the handshake but is not worth failing
    /// the whole setup over.
    private static func optionalText(_ path: String) async -> String? {
        try? await text(path)
    }

    // MARK: Packing

    private static func packPKCS12(certificate: String,
                                   key: String,
                                   chain: String?,
                                   password: String) throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0

        let code = crucible_pem_to_pkcs12(certificate, key, chain, password, &bytes, &length)
        guard code == CRZOk.rawValue, let bytes, length > 0 else {
            throw BackloopError.conversionFailed(code)
        }
        defer { crucible_free(bytes) }

        return Data(bytes: bytes, count: length)
    }

    // MARK: Expiry

    /// Reads notAfter straight off the leaf, so the caller can re-fetch before
    /// the installer starts rejecting the handshake.
    private static func expiry(ofPEMCertificate pem: String) -> Date? {
        var seconds: Int64 = 0
        guard crucible_pem_certificate_not_after(pem, &seconds) == CRZOk.rawValue,
              seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
