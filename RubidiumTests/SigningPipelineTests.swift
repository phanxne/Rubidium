//
//  SigningPipelineTests.swift
//  RubidiumTests
//
//  The signing stage, run for real: an app goes in, a signed app comes out, and
//  what came out is read back.
//
//  Until this existed nothing in the test suite ever signed anything. The
//  install server, the manifest and the certificates each had tests; the step
//  between "an IPA" and "an IPA iOS will accept" had none, and it is where
//  an install fails with nothing more to say than "Unable to Install".
//
//  Everything is built here: a tiny app bundle around an executable that is
//  already a valid Mach-O (the test host's own), a throwaway certificate, and a
//  provisioning profile in the wrapped form the parser reads. The signature is
//  therefore not one a device would trust - that is the one thing this cannot
//  stand in for - but its structure, its identity and the agreement between
//  the signed app and the install manifest are all real.
//

import XCTest
@testable import Rubidium

final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}

final class SigningPipelineTests: XCTestCase {

    // MARK: Fixtures

    /// "iPhone Developer: Test (ABCDE12345)", issued by a fixture CA that travels in
    /// the p12: zsign needs an issuer it can identify - Apple's WWDR intermediate, or
    /// a chain in the p12 - and a bare self-signed certificate has neither.
    private static let p12Base64 =
        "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"
      + "neZbNzd5bx2rAgIIAA=="

    private static let certificateBase64 =
        "MIID6DCCAtCgAwIBAgIUAoBmOrJmbp7Ua/b7xsEhxvJRUwIwDQYJKoZIhvcNAQELBQAwYTExMC8GA1UEAwwoRml4dHVyZSBXb3Js"
      + "ZHdpZGUgRGV2ZWxvcGVyIFJlbGF0aW9ucyBDQTEQMA4GA1UECwwHRml4dHVyZTENMAsGA1UECgwEVGVzdDELMAkGA1UEBhMCVVMw"
      + "HhcNMjYxMDE0MTgwNjIyWhcNMzYxMDExMTgwNjIyWjCBgDEaMBgGCgmSJomT8ixkAQEMCkFCQ0RFMTIzNDUxLDAqBgNVBAMMI2lQ"
      + "aG9uZSBEZXZlbG9wZXI6IFRlc3QgKEFCQ0RFMTIzNDUpMRMwEQYDVQQLDApBQkNERTEyMzQ1MRIwEAYDVQQKDAlUZXN0IFRlYW0x"
      + "CzAJBgNVBAYTAlVTMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnA4iaAQLfT4d6Ip/YFjZYtcfKjFyeu3U3uUCIzRK"
      + "fcoRZM29Egflo16jvNMu50a9TPOyDAdXHKP4A4iCxNLodswBPy/gwa79ZJSp2ovM/VJPWlCnndGoQSdH88dZM4XmNKHmV/djzmm9"
      + "V45eyjXfs4MaGFUmBU6pdTSL7ZFXMm8FZsEPz2BUUfT94Fn3FQ+ySGDKu+Dz2nzMpfIFCN8VUSFtcyVspvqL8/pMbN7oYvxi9YQA"
      + "hs3kGHaNj3aWvju0Nfq8WhXmu2zp2zpTcbX447mzWpTzB8DGLruMihVkHh5cKweUPe8Gxuy9U1BZzJI6y2Ru/f6Wkiu0zYtKGj7p"
      + "SwIDAQABo3gwdjAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB/wQEAwIHgDAWBgNVHSUBAf8EDDAKBggrBgEFBQcDAzAdBgNVHQ4EFgQU"
      + "NtYQEt1Ev7HaDs/RBaJYC+IzjX8wHwYDVR0jBBgwFoAUKvH36/b2WL40pr+2XU2g7TYKOZQwDQYJKoZIhvcNAQELBQADggEBAGkx"
      + "uovATxGfLLg9+TmfqY6Xo1nd7CFUaB1Em80PuV9HZOkJK06TbY4B2VSlbC56bWvAe/3qkRA21sJNOoqCM4JeEEMQQnBL49Ylp84S"
      + "UoO4NCAIUpn+FLt2opLXpndoaalNCQVIGfRb+zmWwkyjDuQVLg9gTF4aeFCU49HA6yJpN11P/T0HCo/svLO2LSqEu6KW53ebl6En"
      + "fNmCJDJO0Z4EmmcNSKUjpCnIVVjAYRXfyVJvi0kB8+dG5G/dQ7MtI1po4X3sA1R6tXF2zy7Q2sRkLPdZfBpzmt2HhmoyHVLtE1YF"
      + "CUOOpeV9XKj5NpZstSnzAnfO1WmkC6G8RUjricE="

    private let team = "ABCDE12345"

    /// A provisioning profile for com.example.fixture, in the real envelope: a CMS
    /// SignedData structure, signed here with the fixture certificate rather than
    /// by Apple. zsign decodes it as CMS to read the team identifier, so a plist
    /// merely wrapped in bytes - which is all Rubidium's own parser needs - is
    /// rejected with "Can't find TeamId".
    private static let profileBase64 =
        "MIIRVAYJKoZIhvcNAQcCoIIRRTCCEUECAQExDTALBglghkgBZQMEAgEwggquBgkqhkiG9w0BBwGgggqfBIIKmzw/eG1sIHZlcnNp"
      + "b249IjEuMCIgZW5jb2Rpbmc9IlVURi04Ij8+CjwhRE9DVFlQRSBwbGlzdCBQVUJMSUMgIi0vL0FwcGxlLy9EVEQgUExJU1QgMS4w"
      + "Ly9FTiIgImh0dHA6Ly93d3cuYXBwbGUuY29tL0RURHMvUHJvcGVydHlMaXN0LTEuMC5kdGQiPgo8cGxpc3QgdmVyc2lvbj0iMS4w"
      + "Ij4KPGRpY3Q+Cgk8a2V5PkFwcElETmFtZTwva2V5PgoJPHN0cmluZz5GaXh0dXJlPC9zdHJpbmc+Cgk8a2V5PkFwcGxpY2F0aW9u"
      + "SWRlbnRpZmllclByZWZpeDwva2V5PgoJPGFycmF5PgoJCTxzdHJpbmc+QUJDREUxMjM0NTwvc3RyaW5nPgoJPC9hcnJheT4KCTxr"
      + "ZXk+Q3JlYXRpb25EYXRlPC9rZXk+Cgk8ZGF0ZT4yMDI2LTEwLTEzVDE4OjA2OjIyWjwvZGF0ZT4KCTxrZXk+RGV2ZWxvcGVyQ2Vy"
      + "dGlmaWNhdGVzPC9rZXk+Cgk8YXJyYXk+CgkJPGRhdGE+CgkJTUlJRDZEQ0NBdENnQXdJQkFnSVVBb0JtT3JKbWJwN1VhL2I3eHNF"
      + "aHh2SlJVd0l3RFFZSktvWklodmNOCgkJQVFFTEJRQXdZVEV4TUM4R0ExVUVBd3dvUm1sNGRIVnlaU0JYYjNKc1pIZHBaR1VnUkdW"
      + "MlpXeHZjR1Z5CgkJSUZKbGJHRjBhVzl1Y3lCRFFURVFNQTRHQTFVRUN3d0hSbWw0ZEhWeVpURU5NQXNHQTFVRUNnd0VWR1Z6CgkJ"
      + "ZERFTE1Ba0dBMVVFQmhNQ1ZWTXdIaGNOTWpZeE1ERTBNVGd3TmpJeVdoY05Nell4TURFeE1UZ3dOakl5CgkJV2pDQmdERWFNQmdH"
      + "Q2dtU0pvbVQ4aXhrQVFFTUNrRkNRMFJGTVRJek5EVXhMREFxQmdOVkJBTU1JMmxRCgkJYUc5dVpTQkVaWFpsYkc5d1pYSTZJRlJs"
      + "YzNRZ0tFRkNRMFJGTVRJek5EVXBNUk13RVFZRFZRUUxEQXBCCgkJUWtORVJURXlNelExTVJJd0VBWURWUVFLREFsVVpYTjBJRlJs"
      + "WVcweEN6QUpCZ05WQkFZVEFsVlRNSUlCCgkJSWpBTkJna3Foa2lHOXcwQkFRRUZBQU9DQVE4QU1JSUJDZ0tDQVFFQW5BNGlhQVFM"
      + "ZlQ0ZDZJcC9ZRmpaCgkJWXRjZktqRnlldTNVM3VVQ0l6UktmY29SWk0yOUVnZmxvMTZqdk5NdTUwYTlUUE95REFkWEhLUDRBNGlD"
      + "CgkJeE5Mb2Rzd0JQeS9nd2E3OVpKU3Ayb3ZNL1ZKUFdsQ25uZEdvUVNkSDg4ZFpNNFhtTktIbVYvZGp6bW05CgkJVjQ1ZXlqWGZz"
      + "NE1hR0ZVbUJVNnBkVFNMN1pGWE1tOEZac0VQejJCVVVmVDk0Rm4zRlEreVNHREt1K0R6CgkJMm56TXBmSUZDTjhWVVNGdGN5VnNw"
      + "dnFMOC9wTWJON29ZdnhpOVlRQWhzM2tHSGFOajNhV3ZqdTBOZnE4CgkJV2hYbXUyenAyenBUY2JYNDQ3bXpXcFR6QjhER0xydU1p"
      + "aFZrSGg1Y0t3ZVVQZThHeHV5OVUxQlp6Skk2CgkJeTJSdS9mNldraXUwell0S0dqN3BTd0lEQVFBQm8zZ3dkakFNQmdOVkhSTUJB"
      + "ZjhFQWpBQU1BNEdBMVVkCgkJRHdFQi93UUVBd0lIZ0RBV0JnTlZIU1VCQWY4RUREQUtCZ2dyQmdFRkJRY0RBekFkQmdOVkhRNEVG"
      + "Z1FVCgkJTnRZUUV0MUV2N0hhRHMvUkJhSllDK0l6alg4d0h3WURWUjBqQkJnd0ZvQVVLdkgzNi9iMldMNDBwcisyCgkJWFUyZzdU"
      + "WUtPWlF3RFFZSktvWklodmNOQVFFTEJRQURnZ0VCQUdreHVvdkFUeEdmTExnOStUbWZxWTZYCgkJbzFuZDdDRlVhQjFFbTgwUHVW"
      + "OUhaT2tKSzA2VGJZNEIyVlNsYkM1NmJXdkFlLzNxa1JBMjFzSk5Pb3FDCgkJTTRKZUVFTVFRbkJMNDlZbHA4NFNVb080TkNBSVVw"
      + "bitGTHQyb3BMWHBuZG9hYWxOQ1FWSUdmUmIrem1XCgkJd2t5akR1UVZMZzlnVEY0YWVGQ1U0OUhBNnlKcE4xMVAvVDBIQ28vc3ZM"
      + "TzJMU3FFdTZLVzUzZWJsNkVuCgkJZk5tQ0pESk8wWjRFbW1jTlNLVWpwQ25JVlZqQVlSWGZ5Vkp2aTBrQjgrZEc1Ry9kUTdNdEkx"
      + "cG80WDNzCgkJQTFSNnRYRjJ6eTdRMnNSa0xQZFpmQnB6bXQySGhtb3lIVkx0RTFZRkNVT09wZVY5WEtqNU5wWnN0U256CgkJQW5m"
      + "TzFXbWtDNkc4UlVqcmljRT0KCQk8L2RhdGE+Cgk8L2FycmF5PgoJPGtleT5FbnRpdGxlbWVudHM8L2tleT4KCTxkaWN0PgoJCTxr"
      + "ZXk+YXBwbGljYXRpb24taWRlbnRpZmllcjwva2V5PgoJCTxzdHJpbmc+QUJDREUxMjM0NS5jb20uZXhhbXBsZS5maXh0dXJlPC9z"
      + "dHJpbmc+CgkJPGtleT5jb20uYXBwbGUuZGV2ZWxvcGVyLnRlYW0taWRlbnRpZmllcjwva2V5PgoJCTxzdHJpbmc+QUJDREUxMjM0"
      + "NTwvc3RyaW5nPgoJCTxrZXk+Z2V0LXRhc2stYWxsb3c8L2tleT4KCQk8dHJ1ZS8+CgkJPGtleT5rZXljaGFpbi1hY2Nlc3MtZ3Jv"
      + "dXBzPC9rZXk+CgkJPGFycmF5PgoJCQk8c3RyaW5nPkFCQ0RFMTIzNDUuKjwvc3RyaW5nPgoJCTwvYXJyYXk+Cgk8L2RpY3Q+Cgk8"
      + "a2V5PkV4cGlyYXRpb25EYXRlPC9rZXk+Cgk8ZGF0ZT4yMDM0LTEyLTMxVDE4OjA2OjIyWjwvZGF0ZT4KCTxrZXk+TmFtZTwva2V5"
      + "PgoJPHN0cmluZz5GaXh0dXJlIERldmVsb3BtZW50PC9zdHJpbmc+Cgk8a2V5PlBsYXRmb3JtPC9rZXk+Cgk8YXJyYXk+CgkJPHN0"
      + "cmluZz5pT1M8L3N0cmluZz4KCTwvYXJyYXk+Cgk8a2V5PlByb3Zpc2lvbmVkRGV2aWNlczwva2V5PgoJPGFycmF5PgoJCTxzdHJp"
      + "bmc+MDAwMDgxMTAtMDAwQTFCMkMzRDRFNUY2Nzwvc3RyaW5nPgoJPC9hcnJheT4KCTxrZXk+VGVhbUlkZW50aWZpZXI8L2tleT4K"
      + "CTxhcnJheT4KCQk8c3RyaW5nPkFCQ0RFMTIzNDU8L3N0cmluZz4KCTwvYXJyYXk+Cgk8a2V5PlRlYW1OYW1lPC9rZXk+Cgk8c3Ry"
      + "aW5nPlRlc3QgVGVhbTwvc3RyaW5nPgoJPGtleT5VVUlEPC9rZXk+Cgk8c3RyaW5nPjEyMzRBQkNELTAwMDAtMDAwMC0wMDAwLTAw"
      + "MDAwMDAwQkVFRjwvc3RyaW5nPgoJPGtleT5WZXJzaW9uPC9rZXk+Cgk8aW50ZWdlcj4xPC9pbnRlZ2VyPgo8L2RpY3Q+CjwvcGxp"
      + "c3Q+CqCCA+wwggPoMIIC0KADAgECAhQCgGY6smZuntRr9vvGwSHG8lFTAjANBgkqhkiG9w0BAQsFADBhMTEwLwYDVQQDDChGaXh0"
      + "dXJlIFdvcmxkd2lkZSBEZXZlbG9wZXIgUmVsYXRpb25zIENBMRAwDgYDVQQLDAdGaXh0dXJlMQ0wCwYDVQQKDARUZXN0MQswCQYD"
      + "VQQGEwJVUzAeFw0yNjEwMTQxODA2MjJaFw0zNjEwMTExODA2MjJaMIGAMRowGAYKCZImiZPyLGQBAQwKQUJDREUxMjM0NTEsMCoG"
      + "A1UEAwwjaVBob25lIERldmVsb3BlcjogVGVzdCAoQUJDREUxMjM0NSkxEzARBgNVBAsMCkFCQ0RFMTIzNDUxEjAQBgNVBAoMCVRl"
      + "c3QgVGVhbTELMAkGA1UEBhMCVVMwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCcDiJoBAt9Ph3oin9gWNli1x8qMXJ6"
      + "7dTe5QIjNEp9yhFkzb0SB+WjXqO80y7nRr1M87IMB1cco/gDiILE0uh2zAE/L+DBrv1klKnai8z9Uk9aUKed0ahBJ0fzx1kzheY0"
      + "oeZX92POab1Xjl7KNd+zgxoYVSYFTql1NIvtkVcybwVmwQ/PYFRR9P3gWfcVD7JIYMq74PPafMyl8gUI3xVRIW1zJWym+ovz+kxs"
      + "3uhi/GL1hACGzeQYdo2Pdpa+O7Q1+rxaFea7bOnbOlNxtfjjubNalPMHwMYuu4yKFWQeHlwrB5Q97wbG7L1TUFnMkjrLZG79/paS"
      + "K7TNi0oaPulLAgMBAAGjeDB2MAwGA1UdEwEB/wQCMAAwDgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMB0G"
      + "A1UdDgQWBBQ21hAS3US/sdoOz9EFolgL4jONfzAfBgNVHSMEGDAWgBQq8ffr9vZYvjSmv7ZdTaDtNgo5lDANBgkqhkiG9w0BAQsF"
      + "AAOCAQEAaTG6i8BPEZ8suD35OZ+pjpejWd3sIVRoHUSbzQ+5X0dk6QkrTpNtjgHZVKVsLnpta8B7/eqREDbWwk06ioIzgl4QQxBC"
      + "cEvj1iWnzhJSg7g0IAhSmf4Uu3aiktemd2hpqU0JBUgZ9Fv7OZbCTKMO5BUuD2BMXhp4UJTj0cDrImk3XU/9PQcKj+y8s7YtKoS7"
      + "opbnd5uXoSd82YIkMk7RngSaZw1IpSOkKchVWMBhFd/JUm+LSQHz50bkb91Dsy0jWmjhfewDVHq1cXbPLtDaxGQs91l8GnOa3YeG"
      + "ajIdUu0TVgUJQ46l5X1cqPk2lmy1KfMCd87VaaQLobxFSOuJwTGCAokwggKFAgEBMHkwYTExMC8GA1UEAwwoRml4dHVyZSBXb3Js"
      + "ZHdpZGUgRGV2ZWxvcGVyIFJlbGF0aW9ucyBDQTEQMA4GA1UECwwHRml4dHVyZTENMAsGA1UECgwEVGVzdDELMAkGA1UEBhMCVVMC"
      + "FAKAZjqyZm6e1Gv2+8bBIcbyUVMCMAsGCWCGSAFlAwQCAaCB5DAYBgkqhkiG9w0BCQMxCwYJKoZIhvcNAQcBMBwGCSqGSIb3DQEJ"
      + "BTEPFw0yNjEwMTQxODA2MjJaMC8GCSqGSIb3DQEJBDEiBCDCJn/VQMpCqabTxK+oQRnktPDEaGqSH0mKVo1YBiTmkDB5BgkqhkiG"
      + "9w0BCQ8xbDBqMAsGCWCGSAFlAwQBKjALBglghkgBZQMEARYwCwYJYIZIAWUDBAECMAoGCCqGSIb3DQMHMA4GCCqGSIb3DQMCAgIA"
      + "gDANBggqhkiG9w0DAgIBQDAHBgUrDgMCBzANBggqhkiG9w0DAgIBKDANBgkqhkiG9w0BAQEFAASCAQBMl7mvo1/XapcWaBmzLs8A"
      + "GfOvdt1IUhju4TWSEYWzm4HPgaSyCCupBAWkraP3efnspDNz+q48/W9bvBXh8umeKrD7aK8SaR1C67hRx86abJP6Af+6LdZI4VsG"
      + "oD4CH4rt1TCy6jReU+Gh/pSGsfoT8daYbuiLyBJlcM98MwgMioxDjhLDzaYa2zkj43XMX47SqGIKNEWi229dujQPQV7NLjxXO5RR"
      + "656P1uhMXpJs5douWlFPRkioFANK6J2I7kEJMxFClXBE2JZeZJ6u5oHXYiQItmTbT22Rw/I28SJMwTZ4m1v82iGJ0nGg+t1kIQV0"
      + "FgAzCqShtVoVNliLiwUR"

    private func profile(bundleID: String) throws -> Data {
        XCTAssertEqual(bundleID, "com.example.fixture", "the fixture profile is for one identifier")
        return try XCTUnwrap(Data(base64Encoded: Self.profileBase64))
    }

    /// An IPA holding one app whose executable is a real Mach-O.
    private func makeIPA(bundleID: String) async throws -> URL {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("signfixture-\(UUID().uuidString)", isDirectory: true)
        let root = work.appendingPathComponent("src", isDirectory: true)
        let app = root.appendingPathComponent("Payload/Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }

        let executable = try XCTUnwrap(Bundle.main.executableURL)
        try FileManager.default.copyItem(at: executable, to: app.appendingPathComponent("Fixture"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: app.appendingPathComponent("Fixture").path)

        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": "Fixture",
            "CFBundleName": "Fixture",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "7",
            "CFBundlePackageType": "APPL",
            "MinimumOSVersion": "15.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))

        let ipa = work.appendingPathComponent("input.ipa")
        try await ZsignBridge.zip(directory: root, to: ipa)
        return ipa
    }

    private func request(input: URL, output: URL, bundleID: String) throws -> SigningRequest {
        let material = CertificateMaterial(
            displayName: "Fixture",
            keyData: try XCTUnwrap(Data(base64Encoded: Self.p12Base64)),
            keyFileExtension: "p12",
            certificateDER: try XCTUnwrap(Data(base64Encoded: Self.certificateBase64)),
            password: "test",
            profileData: try profile(bundleID: bundleID))
        return SigningRequest(inputIPA: input, outputIPA: output,
                              certificate: material, options: SigningOptions())
    }

    // MARK: The signed app

    func testSigningProducesAnIPAWhoseAppCarriesASignatureAndAProfile() async throws {
        let input = try await makeIPA(bundleID: "com.example.fixture")
        let output = input.deletingLastPathComponent().appendingPathComponent("signed.ipa")

        let lines = LogCollector()
        let result: SigningResult
        do {
            result = try await SigningService.shared.sign(
                try request(input: input, output: output, bundleID: "com.example.fixture"),
                onLogLine: { lines.add($0) },
                progress: { _ in })
        } catch {
            XCTFail("signing failed - zsign said:\n\(lines.text)")
            throw error
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path), "no signed IPA was produced")

        let unpacked = input.deletingLastPathComponent().appendingPathComponent("unpacked", isDirectory: true)
        try await ZsignBridge.unzip(archive: output, into: unpacked)
        let app = unpacked.appendingPathComponent("Payload/Fixture.app")

        // A signature is only a signature if it has all three parts.
        let resources = app.appendingPathComponent("_CodeSignature/CodeResources")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.path), "no CodeResources")
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("embedded.mobileprovision").path),
                      "the profile was not embedded")
        let binary = try Data(contentsOf: app.appendingPathComponent("Fixture"))
        XCTAssertNotNil(binary.range(of: Data([0xFA, 0xDE, 0x0C, 0xC0])),
                        "the executable has no code-signature superblob")

    }

    /// What the install manifest will say must be what the signed app says, or iOS
    /// fails the install with no explanation. The coordinator builds the manifest
    /// from `resolved ?? original`, so that is the value checked here against the
    /// identifier inside the signed app.
    func testTheSignedAppAndTheManifestAgreeOnIdentity() async throws {
        for rename in [nil, "com.example.renamed"] {
            let input = try await makeIPA(bundleID: "com.example.fixture")
            let output = input.deletingLastPathComponent().appendingPathComponent("signed-\(rename ?? "same").ipa")

            var signing = try request(input: input, output: output, bundleID: "com.example.fixture")
            signing.options.bundleIdentifier = rename

            let result = try await SigningService.shared.sign(signing, progress: { _ in })
            let manifestIdentifier = try XCTUnwrap(result.resolvedBundleIdentifier ?? result.originalBundleIdentifier)

            let unpacked = input.deletingLastPathComponent()
                .appendingPathComponent("unpacked-\(rename ?? "same")", isDirectory: true)
            try await ZsignBridge.unzip(archive: output, into: unpacked)
            let info = try XCTUnwrap(NSDictionary(
                contentsOf: unpacked.appendingPathComponent("Payload/Fixture.app/Info.plist")))

            XCTAssertEqual(info["CFBundleIdentifier"] as? String, manifestIdentifier,
                           "manifest and signed app disagree (rename: \(rename ?? "none"))")
            XCTAssertEqual(manifestIdentifier, rename ?? "com.example.fixture")
            XCTAssertEqual(result.version, "1.2.3")
        }
    }

    // MARK: A whole install, with the test standing in for iOS

    /// Signs the fixture and returns it with the identity the manifest must carry.
    private func signedFixture() async throws -> (ipa: URL, identifier: String, version: String) {
        let input = try await makeIPA(bundleID: "com.example.fixture")
        let output = input.deletingLastPathComponent().appendingPathComponent("served.ipa")
        let result = try await SigningService.shared.sign(
            try request(input: input, output: output, bundleID: "com.example.fixture"),
            progress: { _ in })
        return (output,
                try XCTUnwrap(result.resolvedBundleIdentifier ?? result.originalBundleIdentifier),
                try XCTUnwrap(result.version))
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func assets(of manifest: [String: Any]) throws -> [[String: Any]] {
        let item = try XCTUnwrap((manifest["items"] as? [[String: Any]])?.first)
        return try XCTUnwrap(item["assets"] as? [[String: Any]])
    }

    private func metadata(of manifest: [String: Any]) throws -> [String: Any] {
        let item = try XCTUnwrap((manifest["items"] as? [[String: Any]])?.first)
        return try XCTUnwrap(item["metadata"] as? [String: Any])
    }

    /// What iOS reads out of an itms-services link: the `url` parameter, one layer
    /// of percent-encoding removed.
    private func manifestURL(in link: URL) throws -> URL {
        let components = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "itms-services")
        XCTAssertEqual(components.queryItems?.first { $0.name == "action" }?.value, "download-manifest")
        let value = try XCTUnwrap(components.queryItems?.first { $0.name == "url" }?.value)
        return try XCTUnwrap(URL(string: value))
    }

    /// Set by the Fully Local test: the root the app made, which stands in for the
    /// one switch a person turns on. Nil means default system trust.
    private var trustedRoot: Data?

    private func get(_ url: URL, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        // The system's own trust evaluation and nothing else - no delegate that
        // accepts a certificate, which is exactly what iOS's installer applies.
        // For the local certificate the one difference is the root: it is this
        // device's own, trusted by hand, so the chain is checked against it.
        let session = trustedRoot.map {
            URLSession(configuration: .ephemeral, delegate: AnchoredTrust(rootDER: $0), delegateQueue: nil)
        } ?? URLSession(configuration: .ephemeral)
        let (data, response) = try await session.data(for: request)
        return (data, try XCTUnwrap(response as? HTTPURLResponse))
    }

    /// Fully Local, from the coordinator's own code to the last byte: the link it
    /// builds, the manifest behind it, every asset the manifest names, and the
    /// signed IPA - fetched over TLS by localhost, against the root the app made.
    @MainActor
    func testFullyLocalInstallEndToEnd() async throws {
        UserDefaults.standard.removeObject(forKey: InstallMethod.defaultsKey)

        let tls = TLSIdentityStore(defaults: UserDefaults(suiteName: "e2e-\(UUID().uuidString)")!)
        _ = try await tls.adoptLocalCertificate()
        trustedRoot = try tls.rootCertificateDER()

        let fixture = try await signedFixture()
        let coordinator = InstallCoordinator()
        defer { coordinator.stopServing() }

        let handoff = try await coordinator.startServing(
            ipa: fixture.ipa, bundleIdentifier: fixture.identifier, version: fixture.version,
            title: "Fixture", tls: tls, job: InstallJob(displayName: "Fixture"))
        XCTAssertFalse(handoff.inSafari)

        // iOS opens the link, reads the manifest URL out of it, and fetches it.
        let manifestLink = try manifestURL(in: handoff.url)
        XCTAssertEqual(manifestLink.scheme, "https")
        let (manifestData, manifestResponse) = try await get(manifestLink)
        XCTAssertEqual(manifestResponse.statusCode, 200)
        XCTAssertEqual(manifestResponse.value(forHTTPHeaderField: "Content-Type"), "text/xml")
        let manifest = try plist(manifestData)

        // It fetches every asset the manifest names.
        let named = try assets(of: manifest)
        XCTAssertEqual(named.compactMap { $0["kind"] as? String },
                       ["software-package", "display-image", "full-size-image"])
        var packageURL: URL?
        for asset in named {
            let url = try XCTUnwrap(URL(string: try XCTUnwrap(asset["url"] as? String)))
            if asset["kind"] as? String == "software-package" { packageURL = url }
            let (_, response) = try await get(url, range: asset["kind"] as? String == "software-package" ? "bytes=0-99" : nil)
            XCTAssertTrue([200, 206].contains(response.statusCode), "\(asset["kind"] ?? "?") \(url): \(response.statusCode)")
        }

        // The package is the signed IPA, whole and in ranges.
        let package = try XCTUnwrap(packageURL)
        let served = try Data(contentsOf: fixture.ipa)
        let (whole, wholeResponse) = try await get(package)
        XCTAssertEqual(wholeResponse.statusCode, 200)
        XCTAssertEqual(whole, served, "what iOS downloads is not the signed IPA")
        let (tail, tailResponse) = try await get(package, range: "bytes=\(served.count - 500)-")
        XCTAssertEqual(tailResponse.statusCode, 206)
        XCTAssertEqual(tail, served.suffix(500))

        // And the manifest describes that app.
        let meta = try metadata(of: manifest)
        XCTAssertEqual(meta["bundle-identifier"] as? String, fixture.identifier)
        XCTAssertEqual(meta["bundle-version"] as? String, fixture.version)
        XCTAssertEqual(meta["kind"] as? String, "software")
        XCTAssertEqual(coordinator.delivery.payloadCompleted, true)
    }

    /// Semi Local, with a live manifest endpoint: the page the Safari view loads,
    /// the link in it, the manifest the endpoint builds from that link, and the
    /// IPA that manifest points back at. The one thing it does not do is hand the
    /// result to iOS.
    ///
    /// There is no default endpoint, so this runs only when one is supplied:
    /// `RUBIDIUM_MANIFEST_ENDPOINT=https://<yours>/genPlist`.
    @MainActor
    func testSemiLocalInstallEndToEnd() async throws {
        guard let endpoint = InstallMethod.endpoint(
                from: ProcessInfo.processInfo.environment["RUBIDIUM_MANIFEST_ENDPOINT"]) else {
            throw XCTSkip("Set RUBIDIUM_MANIFEST_ENDPOINT to an HTTPS manifest endpoint to run this.")
        }
        let defaults = UserDefaults.standard
        defaults.set(InstallMethod.semiLocal.rawValue, forKey: InstallMethod.defaultsKey)
        defaults.set(true, forKey: InstallMethod.loopbackKey)
        defaults.set(endpoint.absoluteString, forKey: InstallMethod.manifestEndpointKey)
        defer {
            defaults.removeObject(forKey: InstallMethod.defaultsKey)
            defaults.removeObject(forKey: InstallMethod.loopbackKey)
            defaults.removeObject(forKey: InstallMethod.manifestEndpointKey)
        }

        let fixture = try await signedFixture()
        let coordinator = InstallCoordinator()
        defer { coordinator.stopServing() }

        let handoff = try await coordinator.startServing(
            ipa: fixture.ipa, bundleIdentifier: fixture.identifier, version: fixture.version,
            title: "Fixture App", tls: TLSIdentityStore(defaults: UserDefaults(suiteName: "e2e-\(UUID().uuidString)")!),
            job: InstallJob(displayName: "Fixture"))
        XCTAssertTrue(handoff.inSafari)
        XCTAssertEqual(handoff.url.scheme, "http", "Semi Local serves plain HTTP")

        // Safari loads the page, and the page sends it to the install link.
        let (pageData, pageResponse) = try await get(handoff.url)
        XCTAssertEqual(pageResponse.statusCode, 200)
        let html = String(decoding: pageData, as: UTF8.self)
        let marker = "window.location=\""
        let start = try XCTUnwrap(html.range(of: marker)).upperBound
        let end = try XCTUnwrap(html[start...].firstIndex(of: "\""))
        let link = try XCTUnwrap(URL(string: String(html[start..<end])))

        // iOS reads the manifest URL out of the link and fetches it - from the
        // real endpoint, which is the part that cannot be reasoned about offline.
        let serviceURL = try manifestURL(in: link)
        XCTAssertEqual(serviceURL.host, endpoint.host)
        let manifestData: Data
        do {
            let (data, response) = try await get(serviceURL)
            XCTAssertEqual(response.statusCode, 200, "the manifest endpoint refused the request")
            manifestData = data
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .timedOut].contains(error.code) {
            throw XCTSkip("the manifest endpoint is unreachable: \(error.localizedDescription)")
        }
        let manifest = try plist(manifestData)

        // The manifest says what the signed app says, and points back here.
        let meta = try metadata(of: manifest)
        XCTAssertEqual(meta["bundle-identifier"] as? String, fixture.identifier)
        XCTAssertEqual(meta["bundle-version"] as? String, fixture.version)
        XCTAssertEqual(meta["title"] as? String, "Fixture App")
        let package = try XCTUnwrap(URL(string: try XCTUnwrap(try assets(of: manifest).first?["url"] as? String)))
        XCTAssertEqual(package.scheme, "http")
        XCTAssertEqual(package.host, "127.0.0.1")

        let (bytes, response) = try await get(package)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(bytes, try Data(contentsOf: fixture.ipa))
        XCTAssertTrue(coordinator.delivery.started)
        XCTAssertTrue(coordinator.delivery.payloadCompleted)
    }
}

