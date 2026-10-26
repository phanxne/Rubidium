import XCTest
@testable import Rubidium

@MainActor
final class DeviceAppScannerTests: XCTestCase {

    private func device(_ id: String, version: String? = "1.0", type: String = "User",
                        signer: String? = "Apple Development: someone") -> DeviceApp {
        DeviceApp(bundleIdentifier: id, name: id, version: version,
                  applicationType: type, signerIdentity: signer)
    }

    private func store() -> InstalledStore {
        InstalledStore(stack: .makeInMemory())
    }

    private func record(_ store: InstalledStore, _ id: String) {
        _ = store.record(bundleIdentifier: id, displayName: id, version: "1.0",
                         sourceName: nil, certificateID: nil, libraryItemID: nil)
    }

    func testSideloadedMeansASignedUserAppNotFromTheAppStore() {
        XCTAssertTrue(device("a").isSideloaded)
        XCTAssertFalse(device("a", signer: "Apple iPhone OS Application Signing").isSideloaded)
        XCTAssertFalse(device("a", type: "System").isSideloaded)
        XCTAssertFalse(device("a", signer: nil).isSideloaded)
    }

    func testAnAppOnTheDeviceBecomesConfirmedWithItsRealVersion() {
        let installed = store()
        record(installed, "com.a")
        XCTAssertFalse(installed.apps[0].isConfirmed)

        installed.reconcile(with: [device("com.a", version: "2.0")])

        XCTAssertTrue(installed.apps[0].isConfirmed)
        XCTAssertEqual(installed.apps[0].version, "2.0")
    }

    func testAnAppDeletedFromTheDeviceIsDropped() {
        let installed = store()
        record(installed, "com.gone")
        record(installed, "com.here")

        installed.reconcile(with: [device("com.here")], now: Date().addingTimeInterval(3600))

        XCTAssertEqual(installed.apps.map(\.bundleIdentifier), ["com.here"])
    }

    func testAFreshInstallIsNotDroppedBeforeIOSFinishesIt() {
        let installed = store()
        record(installed, "com.new")

        installed.reconcile(with: [device("com.other")])

        XCTAssertEqual(installed.apps.map(\.bundleIdentifier), ["com.new"])
    }

    func testUnavailableScanTouchesNothingAndListsNothing() {
        let installed = store()
        record(installed, "com.a")
        let devices = DeviceAppsStore()

        devices.apply(.unavailable, to: installed)

        XCTAssertEqual(devices.status, .unavailable)
        XCTAssertTrue(devices.sideloaded.isEmpty)
        XCTAssertEqual(installed.apps.count, 1)
    }

    func testOtherSideloadedAppsExcludeWhatRubidiumAlreadyTracks() {
        let installed = store()
        record(installed, "com.mine")
        let devices = DeviceAppsStore()

        devices.apply(.apps([device("com.mine"), device("com.feather"),
                             device("com.apple.mobilesafari", type: "System", signer: nil)]),
                      to: installed)

        XCTAssertEqual(devices.sideloaded.map(\.bundleIdentifier), ["com.feather"])
    }
}
