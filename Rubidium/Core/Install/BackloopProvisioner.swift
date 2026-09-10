//
//  BackloopProvisioner.swift
//  Rubidium
//
//  Setup for the install server's TLS certificate.
//
//  itms-services is handled by iOS's own installer, which requires HTTPS. The
//  hostname therefore has to be a real one that resolves to this device, and
//  backloop.dev is that: every subdomain of it resolves to 127.0.0.1 and ::1,
//  publicly, for free, with nothing to own or configure. That half still works
//  and is not going anywhere.
//
//  The certificate half changed under us on 4 September 2026.
//
//  What backloop.dev used to publish was a real Let's Encrypt wildcard for
//  `*.backloop.dev` together with its private key, which meant an install
//  needed no setup at all: the certificate was already trusted by every device
//  on earth. That model is dead and cannot be revived by anyone. Publishing a
//  certificate means publishing its key, a publicly trusted certificate whose
//  key is published is by definition compromised, and CA/Browser Forum
//  Baseline Requirements 4.9.1.1 obliges the authority to revoke it within 24
//  hours. Roughly 350 certificates were issued and revoked over the project's
//  life; the last one lasted nine hours, the domain was blocklisted the day
//  after, a commercial replacement lasted two days, and the service stopped.
//
//  So there are now three certificates at that domain and only one of them is
//  usable:
//
//  - `/public/pack.json` - self-signed, published with its key, valid to
//    September 2036. What this file fetches.
//  - `/pack.json` - the last publicly trusted one. Still answers 200, which is
//    exactly why it is worth naming here: it was revoked on 31 July 2026 and
//    expires on 29 October 2026. Never fetch it.
//  - The individual PEM files this code used to download
//    (`backloop.dev-cert.crt`, `backloop.dev-key.part1.pem` and friends) are
//    gone and return 404. That is what broke.
//
//  Self-signed means the one-time cost the old model avoided is now real: iOS
//  will not trust this certificate until the user installs it and turns it on
//  under Certificate Trust Settings. See `installURL`.
//
//  The published private key is still not a secret worth keeping. It only lets
//  someone serve `*.backloop.dev`, a name that resolves to loopback, so the
//  only thing it can impersonate is a server on the attacker's own device.
//  Nothing about the *signed app* depends on it: it protects the transfer from
//  Rubidium to the iOS installer across localhost, and no further.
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
                 + "The service may have changed again. Try again later."
        case .conversionFailed(let code):
            let detail = String(cString: rubidium_zsign_error_string(code))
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
    static let hostname = "rubidium.backloop.dev"

    /// The self-signed pack. Note the `/public/` prefix: the same filename one
    /// level up is the revoked publicly trusted certificate, and it still
    /// answers 200.
    private static let packURL = URL(string: "https://backloop.dev/public/pack.json")!

    /// Where the user installs the certificate so iOS will trust it.
    ///
    /// Opening this in Safari downloads a configuration profile; installing it
    /// puts the certificate on the device, and it then has to be switched on
    /// under Settings › General › About › Certificate Trust Settings. Both
    /// steps are needed, and neither can be done by an app on the user's
    /// behalf - `SecTrustSettingsSetTrustSettings` is macOS-only.
    static let installURL = URL(string: "https://backloop.dev/public/backloop.dev-cert.crt")!

    /// Downloads the current certificate and packs it into a p12.
    static func fetch() async throws -> BackloopIdentity {
        let pack = try await downloadPack()

        // The key is published in two halves. backloop.dev split it after an
        // automated secret scanner found the single-file version and had the
        // certificate revoked; joining them is what the service documents, not
        // a workaround. (It did not save that certificate either - the last
        // two were revoked with the split in place - but the format stayed.)
        //
        // `key11` also exists in the JSON and is a decoy reading "XXXXXX DUMMY
        // STRING XXXXXXX". Reading the halves by name rather than by position
        // is what keeps it out.
        let key = pack.key1 + pack.key2

        guard pack.cert.contains("-----BEGIN CERTIFICATE-----"),
              key.contains("-----BEGIN"), key.contains("-----END") else {
            throw BackloopError.malformedResponse
        }

        // A password is pointless for a key that is already public, but
        // SecPKCS12Import is markedly less reliable with an empty one, so the
        // bundle gets a fixed passphrase that never leaves this device.
        let password = "rubidium"

        // Self-signed, so `ca` is the leaf again rather than an issuer above
        // it. Passing it as a chain would put the same certificate in the
        // bundle twice.
        let chain = pack.ca == pack.cert ? nil : pack.ca

        let p12 = try packPKCS12(certificate: pack.cert,
                                 key: key,
                                 chain: chain,
                                 password: password)

        return BackloopIdentity(p12Data: p12,
                                password: password,
                                hostname: hostname,
                                // The pack states its own expiry; reading the
                                // PEM is the fallback for a pack that stops
                                // carrying `info`.
                                expiresAt: pack.expiresAt ?? expiry(ofPEMCertificate: pack.cert))
    }

    // MARK: Downloading

    private struct Pack: Decodable {
        let cert: String
        let ca: String
        let key1: String
        let key2: String
        let expiresAt: Date?

        private struct Info: Decodable {
            let notAfter: String?
        }

        private enum CodingKeys: String, CodingKey {
            case cert, ca, key1, key2, info
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cert = try container.decode(String.self, forKey: .cert)
            ca = (try? container.decode(String.self, forKey: .ca)) ?? cert
            key1 = try container.decode(String.self, forKey: .key1)
            key2 = try container.decode(String.self, forKey: .key2)

            let info = try? container.decode(Info.self, forKey: .info)
            expiresAt = info?.notAfter.flatMap(Pack.formatter.date(from:))
        }

        /// "2036-09-04T08:27:39.000Z".
        private static let formatter: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
    }

    private static func downloadPack() async throws -> Pack {
        var request = URLRequest(url: packURL)
        // A replaced certificate must not be served from a stale local cache.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20

        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw BackloopError.downloadFailed("HTTP \(http.statusCode)")
            }
            data = body
        } catch let error as BackloopError {
            throw error
        } catch {
            throw BackloopError.downloadFailed(error.localizedDescription)
        }

        guard let pack = try? JSONDecoder().decode(Pack.self, from: data) else {
            throw BackloopError.malformedResponse
        }
        return pack
    }

    // MARK: Packing

    private static func packPKCS12(certificate: String,
                                   key: String,
                                   chain: String?,
                                   password: String) throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0

        let code = rubidium_pem_to_pkcs12(certificate, key, chain, password, &bytes, &length)
        guard code == CRZOk.rawValue, let bytes, length > 0 else {
            throw BackloopError.conversionFailed(code)
        }
        defer { rubidium_free(bytes) }

        return Data(bytes: bytes, count: length)
    }

    // MARK: Expiry

    /// Reads notAfter straight off the leaf, so the caller can re-fetch before
    /// the installer starts rejecting the handshake.
    private static func expiry(ofPEMCertificate pem: String) -> Date? {
        var seconds: Int64 = 0
        guard rubidium_pem_certificate_not_after(pem, &seconds) == CRZOk.rawValue,
              seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
