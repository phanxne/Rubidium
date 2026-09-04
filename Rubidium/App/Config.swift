//
//  Config.swift
//  Rubidium
//
//  Build-wide constants. Everything the user might want to change about the
//  app's identity lives here rather than being scattered through the UI.
//

import Foundation

enum Config {

    static let appName = "Rubidium"
    static let bundleIdentifier = "com.rubidium.app"

    static let repositoryURL = URL(string: "https://github.com/phanxne/rubidium")!

    /// Days before expiry at which the launch banner appears.
    static let certificateWarningDays = StoredCertificate.warningThresholdDays

    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    enum Credits {
        static let zsign = (
            name: "zsign",
            url: URL(string: "https://github.com/zhlynn/zsign")!,
            license: "MIT"
        )
        static let openSSL = (
            name: "OpenSSL",
            url: URL(string: "https://www.openssl.org")!,
            license: "Apache-2.0"
        )
        /// Rubidium follows Feather's architecture but shares no code with it -
        /// Feather is GPL-3.0 and Rubidium is not a derivative work.
        static let inspiration = (
            name: "Feather",
            url: URL(string: "https://github.com/khcrysalis/Feather")!,
            note: "Architectural reference. No code reused."
        )
    }
}
