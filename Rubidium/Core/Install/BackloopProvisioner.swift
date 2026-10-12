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
//  The certificate half is where this gets interesting, and where an earlier
//  version of this file got it wrong in a way that broke every install.
//
//  There are two packs at that domain:
//
//  - `/pack.json` - a real Let's Encrypt wildcard for `*.backloop.dev`,
//    published with its private key. Issued 31 July 2026, expires 29 October
//    2026. Revoked the day it was issued, for the obvious reason: publishing a
//    certificate means publishing its key, a publicly trusted certificate whose
//    key is public is by definition compromised, and CA/Browser Forum Baseline
//    Requirements 4.9.1.1 oblige the authority to revoke it within 24 hours.
//  - `/public/pack.json` - self-signed, also published with its key, valid to
//    September 2036.
//
//  The revoked one is the one to use, and the reasoning that rejected it was
//  the mistake. Revocation is a statement the authority makes; whether it has
//  any effect depends entirely on whether the client checks. This one does not
//  get checked. Let's Encrypt retired OCSP in 2025, so the leaf carries no
//  responder at all - only a CRL distribution point, and neither iOS nor any
//  mainstream TLS client fetches CRLs for leaf certificates. The chain
//  therefore validates against the system trust store exactly as if it had
//  never been revoked, which is verifiable in one command:
//
//      openssl s_server -accept 18445 -cert <leaf+intermediate> -key <key> -www
//      curl https://rubidium.backloop.dev:18445/    # 200, no -k needed
//
//  That is what makes an install work with no setup whatsoever, and it is what
//  every other on-device installer relies on. Preferring the self-signed pack
//  on principle bought nothing - the key is equally public either way - and
//  cost the one thing that mattered: iOS silently refuses the self-signed
//  chain, closing the connection before it requests the manifest, so the
//  install prompt never appears and nothing explains why.
//
//  So the publicly trusted pack is the default and the self-signed one is the
//  fallback. The fallback is not hypothetical: the public leaf expires on
//  29 October 2026, the service that issued it has stopped, and nobody can
//  issue another. When that day comes the fallback takes over and the one-time
//  trust install becomes real - iOS will not trust a self-signed certificate
//  until the user installs it and switches it on under Certificate Trust
//  Settings. See `installURL`, and `TLSTrustProbe` for the check that tells
//  the two situations apart instead of guessing.
//
//  The published private key is still not a secret worth keeping. It only lets
//  someone serve `*.backloop.dev`, a name that resolves to loopback, so the
//  only thing it can impersonate is a server on the attacker's own device.
//  Nothing about the *signed app* depends on it: it protects the transfer from
//  Rubidium to the iOS installer across localhost, and no further.
//

import Foundation

enum BackloopError: LocalizedError {
    /// A failure that may pass: no connection, a timeout, a server error.
    case downloadFailed(String)
    /// The pack is not there any more (404, 410). The one failure that is a
    /// reason to stop wanting it.
    case gone(String)
    case malformedResponse
    case conversionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let detail):
            return "Could not reach backloop.dev: \(detail)"
        case .gone(let detail):
            return "backloop.dev no longer serves that certificate (\(detail))."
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
    /// Whether this chains to a root the device already trusts.
    ///
    /// True for the Let's Encrypt pack, which needs nothing from the user.
    /// False for the self-signed fallback, which needs the trust install and
    /// is worth saying so before the install fails rather than after.
    let isPubliclyTrusted: Bool
    /// Why the self-signed pack was used instead of the public one, when it
    /// was. Nil for the public pack.
    var fallbackReason: String? = nil
}

enum BackloopProvisioner {

    /// The certificate's own name, wildcard and all, used literally as the host.
    ///
    /// This is what Feather does: its install URLs read
    /// `https://*.backloop.dev:<port>/<uuid>.plist`, taken from the pack's
    /// `commonName`. A literal `*` label matches the wildcard DNS record and the
    /// wildcard certificate alike, and installs through it are known to work on
    /// the same devices. An earlier version of this comment said the wildcard
    /// "needs a real label in front of it to match", which was never observed;
    /// it was tested on a Mac that a literal wildcard resolves, parses as a URL
    /// and handshakes.
    static let hostname = "*.backloop.dev"

    /// The publicly trusted pack. Preferred, because a device that already
    /// trusts the issuer needs nothing from the user at all.
    private static let trustedPackURL = URL(string: "https://backloop.dev/pack.json")!

    /// The self-signed pack, used when the one above is expired or gone. Note
    /// the `/public/` prefix - the two are one path segment apart.
    private static let selfSignedPackURL = URL(string: "https://backloop.dev/public/pack.json")!

    /// Where the user installs the certificate so iOS will trust it.
    ///
    /// Opening this in Safari downloads a configuration profile; installing it
    /// puts the certificate on the device, and it then has to be switched on
    /// under Settings › General › About › Certificate Trust Settings. Both
    /// steps are needed, and neither can be done by an app on the user's
    /// behalf - `SecTrustSettingsSetTrustSettings` is macOS-only.
    static let installURL = URL(string: "https://backloop.dev/public/backloop.dev-cert.crt")!

    /// Downloads the best certificate available and packs it into a p12.
    ///
    /// Publicly trusted first. It is only skipped when it cannot work - gone,
    /// malformed, or past its expiry, which is a date this code can read and
    /// which arrives on 29 October 2026. Falling back on any weaker signal
    /// would trade a certificate that installs with no setup for one that
    /// demands two settings screens, so the bar for giving it up is that it is
    /// genuinely unusable.
    static func fetch() async throws -> BackloopIdentity {
        var failure: Error?
        var trusted: Pack?
        do {
            trusted = try await downloadPack(from: trustedPackURL)
        } catch {
            failure = error
        }

        if let trusted {
            let expiry = trusted.expiresAt ?? expiry(ofPEMCertificate: trusted.cert)
            switch decide(trustedFailure: nil, expiry: expiry, now: Date()) {
            case .useTrusted:
                do {
                    return try makeIdentity(from: trusted, isPubliclyTrusted: true)
                } catch {
                    failure = error
                }
            case .fallBack(let reason):
                return try await selfSigned(reason: reason)
            case .fail:
                break
            }
        }

        switch decide(trustedFailure: failure, expiry: nil, now: Date()) {
        case .fallBack(let reason):
            return try await selfSigned(reason: reason)
        case .useTrusted, .fail:
            // Not a reason to give the public certificate up, so nothing is
            // stored and the next install tries again.
            throw failure ?? BackloopError.malformedResponse
        }
    }

    private static func selfSigned(reason: String) async throws -> BackloopIdentity {
        try makeIdentity(from: await downloadPack(from: selfSignedPackURL),
                         isPubliclyTrusted: false,
                         fallbackReason: reason)
    }

    /// What to do about the public pack.
    enum PackDecision: Equatable {
        case useTrusted
        case fallBack(reason: String)
        /// Neither usable nor gone: try again later, and keep what is stored.
        case fail
    }

    /// Whether a public pack that failed, or arrived stale, justifies the
    /// self-signed one.
    ///
    /// This used to be "any error at all", which turned a single bad moment - a
    /// timeout, a dropped connection, a 503 - into a self-signed certificate that
    /// was then stored as good until 2036. From then on every install failed
    /// until the person worked out how to trust a certificate by hand, and
    /// nothing in the app said the public one had ever been wanted. A failure
    /// that may pass is a reason to try again, not to give up; only a pack that is
    /// gone, nonsense, unpackable or past its expiry is.
    static func decide(trustedFailure error: Error?, expiry: Date?, now: Date) -> PackDecision {
        if let error {
            guard let failure = error as? BackloopError else { return .fail }
            switch failure {
            case .downloadFailed:
                return .fail
            case .gone, .malformedResponse, .conversionFailed:
                return .fallBack(reason: failure.localizedDescription)
            }
        }
        if let expiry, expiry <= now {
            return .fallBack(reason: "The public certificate expired on "
                                   + expiry.formatted(date: .abbreviated, time: .omitted) + ".")
        }
        return .useTrusted
    }

    private static func makeIdentity(from pack: Pack,
                                     isPubliclyTrusted: Bool,
                                     fallbackReason: String? = nil) throws -> BackloopIdentity {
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

        // For the trusted pack `ca` is the Let's Encrypt intermediate, and the
        // chain has to carry it: a leaf alone validates on a Mac, which caches
        // intermediates, and then fails on a clean device. For the self-signed
        // pack `ca` is the leaf again, and passing it would put the same
        // certificate in the bundle twice.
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
                                expiresAt: pack.expiresAt ?? expiry(ofPEMCertificate: pack.cert),
                                isPubliclyTrusted: isPubliclyTrusted,
                                fallbackReason: fallbackReason)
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

    private static func downloadPack(from url: URL) async throws -> Pack {
        var request = URLRequest(url: url)
        // A replaced certificate must not be served from a stale local cache.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20

        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                // Gone is permanent; everything else - rate limiting, a server
                // having a bad minute - may not be.
                throw [404, 410].contains(http.statusCode)
                    ? BackloopError.gone("HTTP \(http.statusCode)")
                    : BackloopError.downloadFailed("HTTP \(http.statusCode)")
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
