//
//  LocalCA.swift
//  Rubidium
//
//  A certificate authority that lives on this device, and the server
//  certificate it signs for the local install server.
//
//  A shared, publicly trusted certificate for a name that points at the device
//  cannot be built. What can be built is a root that belongs to this device
//  alone and signs the one certificate the local server needs. It is trusted
//  once, by the person who owns the device, and nothing else on earth trusts it.
//
//  Names: the leaf covers `localhost`, `127.0.0.1` and `::1`, so no DNS is
//  involved and nothing depends on the network, a resolver, an ad blocker or a
//  VPN's idea of what a hostname means.
//

import Foundation

enum LocalCAError: LocalizedError {
    case generationFailed(Int32)
    case issuingFailed(Int32)
    case profileFailed

    var errorDescription: String? {
        switch self {
        case .generationFailed(let code):
            return "The device's certificate authority could not be created (\(code))."
        case .issuingFailed(let code):
            return "The install certificate could not be issued (\(code))."
        case .profileFailed:
            return "The trust profile could not be built."
        }
    }
}

enum LocalCA {

    /// Name shown in Settings › General › About › Certificate Trust Settings.
    static let rootName = "Rubidium Local Install"

    /// Hostname the install server is reached by. Resolves to loopback on every
    /// device without asking anybody, which is why the leaf can name it.
    static let hostname = "localhost"

    /// The root outlives any plausible device. It is trusted by hand, so
    /// replacing it means asking the person to do that again.
    static let rootValidDays: Int32 = 3650

    /// iOS rejects a server certificate valid for more than 825 days. Shorter
    /// is fine, because the root is what was trusted and a new leaf needs no
    /// action from anybody.
    static let leafValidDays: Int32 = 398

    struct Root {
        let certificatePEM: String
        let keyPEM: String
    }

    struct Leaf {
        let certificatePEM: String
        let keyPEM: String
        let notAfter: Date
    }

    static func makeRoot() throws -> Root {
        var certificate: UnsafeMutablePointer<CChar>?
        var key: UnsafeMutablePointer<CChar>?
        let status = rubidium_local_ca_generate(rootName, rootValidDays, &certificate, &key)
        guard status == CRZOk.rawValue, let certificate, let key else {
            throw LocalCAError.generationFailed(status)
        }
        defer { rubidium_free(certificate); rubidium_free(key) }
        return Root(certificatePEM: String(cString: certificate), keyPEM: String(cString: key))
    }

    /// A server certificate under `root`. It always names `localhost` and the two
    /// loopback addresses; `addresses` adds IP addresses - this device's own
    /// network address, for the phones whose loopback does not answer. A name
    /// in `addresses` that is not an IP address is added as a DNS name.
    static func issueLeaf(from root: Root, addresses: [String] = []) throws -> Leaf {
        var certificate: UnsafeMutablePointer<CChar>?
        var key: UnsafeMutablePointer<CChar>?
        let extra = addresses.map { (isIPAddress($0) ? "IP:" : "DNS:") + $0 }.joined(separator: ",")
        let status = rubidium_local_ca_issue_server(root.certificatePEM, root.keyPEM,
                                                    extra.isEmpty ? nil : extra,
                                                    leafValidDays, &certificate, &key)
        guard status == CRZOk.rawValue, let certificate, let key else {
            throw LocalCAError.issuingFailed(status)
        }
        defer { rubidium_free(certificate); rubidium_free(key) }
        let leafPEM = String(cString: certificate)
        return Leaf(certificatePEM: leafPEM,
                    keyPEM: String(cString: key),
                    notAfter: Date(timeIntervalSinceNow: TimeInterval(leafValidDays) * 86_400))
    }

    static func isIPAddress(_ text: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }

    /// The leaf, its key and the root as a PKCS#12, the only form SecPKCS12Import
    /// accepts a server identity in.
    static func makePKCS12(leaf: Leaf, root: Root, password: String) throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0
        let status = rubidium_pem_to_pkcs12(leaf.certificatePEM, leaf.keyPEM, root.certificatePEM,
                                            password, &bytes, &length)
        guard status == CRZOk.rawValue, let bytes else {
            throw LocalCAError.issuingFailed(status)
        }
        defer { rubidium_free(bytes) }
        return Data(bytes: bytes, count: length)
    }

    /// A PEM certificate as DER.
    static func der(ofCertificatePEM pem: String) throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0
        guard rubidium_pem_certificate_to_der(pem, &bytes, &length) == CRZOk.rawValue,
              let bytes else { throw LocalCAError.profileFailed }
        defer { rubidium_free(bytes) }
        return Data(bytes: bytes, count: length)
    }

    /// A configuration profile that installs just the root certificate.
    ///
    /// Unsigned, which iOS marks "Not Signed" and installs anyway on the user's
    /// say-so. Installing it does not make the device trust the root: that is a
    /// separate switch the person has to turn on, and it is the step people miss.
    static func trustProfile(root: Root) throws -> Data {
        let der = try der(ofCertificatePEM: root.certificatePEM)

        let certificatePayload: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": "app.rubidium.localca.root",
            "PayloadUUID": "6F3B9C0A-5D1E-4C77-9B52-7A0E3D4F1A21",
            "PayloadDisplayName": rootName,
            "PayloadContent": der
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "app.rubidium.localca",
            "PayloadUUID": "0B7E2A44-91C3-4F0D-8E6A-2C5B7D9F3E18",
            "PayloadDisplayName": rootName,
            "PayloadDescription": "Lets Rubidium install apps from this device over HTTPS. "
                                + "It only ever signs a certificate for this device's own address and name.",
            "PayloadOrganization": "Rubidium",
            "PayloadContent": [certificatePayload]
        ]
        do {
            return try PropertyListSerialization.data(fromPropertyList: profile,
                                                      format: .xml, options: 0)
        } catch {
            throw LocalCAError.profileFailed
        }
    }
}
