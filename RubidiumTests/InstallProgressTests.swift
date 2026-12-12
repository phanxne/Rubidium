import XCTest
@testable import Rubidium

/// The sign sheet shows a run's progress from the job it is handed. It used to
/// get that job only once the whole run had returned, so for the seconds spent
/// signing the only feedback was a greyed-out button.
@MainActor
final class InstallProgressTests: XCTestCase {

    func testTheJobIsHandedOutBeforeTheRunEnds() async {
        let id = UUID()
        let item = LibraryItem(id: id,
                               displayName: "Missing",
                               bundleIdentifier: "com.example.missing",
                               version: "1.0",
                               kind: .unsigned,
                               fileName: "\(id.uuidString).ipa",
                               fileSize: 1024,
                               createdAt: Date(),
                               sourceName: nil,
                               sourceAppName: nil,
                               originalItemID: nil,
                               certificateID: nil)
        let certificate = StoredCertificate(id: UUID(),
                                            name: "Test Cert",
                                            teamIdentifier: nil,
                                            appIdentifier: nil,
                                            expirationDate: Date().addingTimeInterval(86_400),
                                            createdAt: Date(),
                                            keychainAccount: "missing-\(UUID().uuidString)",
                                            format: .pkcs12,
                                            profileFilename: "missing.mobileprovision",
                                            provisionedDeviceCount: 1,
                                            entitlementKeys: [],
                                            isDefault: true)
        let context = InstallContext(
            tls: TLSIdentityStore(defaults: UserDefaults(suiteName: "progress-\(UUID().uuidString)")!),
            certificates: CertificateStore(stack: .makeInMemory()),
            library: LibraryStore(stack: .makeInMemory()),
            installed: InstalledStore(stack: .makeInMemory()),
            tweaks: TweakStore())
        let coordinator = InstallCoordinator()
        defer { coordinator.stopServing() }

        var handedOut: InstallJob?
        var finishedWhenHandedOut: Bool?
        // The IPA does not exist, so the run fails. What matters is when the
        // job reached the caller, not how the run ended.
        let returned = await coordinator.signAndInstall(item: item,
                                                        certificate: certificate,
                                                        options: .default,
                                                        context: context) { job in
            handedOut = job
            finishedWhenHandedOut = job.stage.isTerminal
        }

        XCTAssertTrue(handedOut === returned, "the job handed out is not the one that ran")
        XCTAssertEqual(finishedWhenHandedOut, false, "the job was only handed out after the run ended")
        XCTAssertTrue(returned.stage.isTerminal)
    }
}
