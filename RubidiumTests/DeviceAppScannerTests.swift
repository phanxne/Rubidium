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

final class DetectionMarkerTests: XCTestCase {

    private func defaults() -> UserDefaults {
        let suite = "marker-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testEachAppGetsItsOwnSlotAndKeepsIt() {
        let d = defaults()
        let a = DetectionMarker.slot(for: "com.a", defaults: d)
        let b = DetectionMarker.slot(for: "com.b", defaults: d)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(DetectionMarker.slot(for: "com.a", defaults: d), a)
        XCTAssertEqual(DetectionMarker.scheme(for: "com.a", defaults: d), "rbm\(a)")
    }

    func testAReleasedSlotIsReused() {
        let d = defaults()
        let a = DetectionMarker.slot(for: "com.a", defaults: d)
        DetectionMarker.release("com.a", defaults: d)
        XCTAssertNil(DetectionMarker.assignedSlot(for: "com.a", defaults: d))
        XCTAssertEqual(DetectionMarker.slot(for: "com.b", defaults: d), a)
    }

    func testAWithdrawnAppKeepsItsSlotForALaterInstall() {
        let d = defaults()
        let a = DetectionMarker.slot(for: "com.a", defaults: d)
        DetectionMarker.claim("com.a", defaults: d)
        DetectionMarker.unclaim("com.a", defaults: d)
        XCTAssertNil(DetectionMarker.assignedSlot(for: "com.a", defaults: d))
        XCTAssertNotEqual(DetectionMarker.slot(for: "com.b", defaults: d), a)
        DetectionMarker.claim("com.a", defaults: d)
        XCTAssertEqual(DetectionMarker.assignedSlot(for: "com.a", defaults: d), a)
    }

    func testSignedOnlyAppsAreRecycledBeforeRecordedOnes() {
        let d = defaults()
        let installed = DetectionMarker.slot(for: "com.installed", defaults: d)
        DetectionMarker.claim("com.installed", defaults: d)
        for index in 0..<DetectionMarker.poolSize * 2 {
            XCTAssertNotEqual(DetectionMarker.slot(for: "com.signed\(index)", defaults: d), installed)
        }
        XCTAssertEqual(DetectionMarker.assignedSlot(for: "com.installed", defaults: d), installed)
    }

    func testAFullPoolStillGivesANewAppAMarker() {
        let d = defaults()
        for index in 0..<DetectionMarker.poolSize { _ = DetectionMarker.slot(for: "com.app\(index)", defaults: d) }
        let slot = DetectionMarker.slot(for: "com.extra", defaults: d)
        XCTAssertTrue((0..<DetectionMarker.poolSize).contains(slot))
    }

    func testEveryPoolSchemeIsDeclaredForQueries() throws {
        let plist = try XCTUnwrap(Bundle(for: Self.self).infoDictionary == nil ? nil : Bundle.main.infoDictionary)
        let declared = Set(plist["LSApplicationQueriesSchemes"] as? [String] ?? [])
        for slot in 0..<DetectionMarker.poolSize {
            XCTAssertTrue(declared.contains(DetectionMarker.scheme(forSlot: slot)), "slot \(slot)")
        }
    }
}

@MainActor
final class MarkerReconcileTests: XCTestCase {

    func testASignedAppTakesItsSlotOnlyWhenTheInstallIsRecorded() {
        let installed = InstalledStore(stack: .makeInMemory())
        let id = "com.marker.pending.\(UUID().uuidString)"
        defer { DetectionMarker.release(id) }

        let slot = DetectionMarker.slot(for: id)
        XCTAssertNil(DetectionMarker.assignedSlot(for: id), "Signing alone must not hold a slot")

        _ = installed.record(bundleIdentifier: id, displayName: "P", version: nil,
                             sourceName: nil, certificateID: nil, libraryItemID: nil)
        XCTAssertEqual(DetectionMarker.assignedSlot(for: id), slot)
    }

    func testAnAppIsOnlyDroppedAfterItsMarkerHasAnsweredOnce() {
        let installed = InstalledStore(stack: .makeInMemory())
        _ = installed.record(bundleIdentifier: "com.marker.never", displayName: "N", version: nil,
                             sourceName: nil, certificateID: nil, libraryItemID: nil)
        _ = installed.record(bundleIdentifier: "com.marker.gone", displayName: "G", version: nil,
                             sourceName: nil, certificateID: nil, libraryItemID: nil)
        DetectionMarker.markSeen("com.marker.gone")
        let later = Date().addingTimeInterval(3600)

        installed.reconcile(markersPresent: [], now: later)

        XCTAssertEqual(installed.apps.map(\.bundleIdentifier), ["com.marker.never"])
        DetectionMarker.release("com.marker.never")
    }

    func testAnAnsweringMarkerConfirmsTheApp() {
        let installed = InstalledStore(stack: .makeInMemory())
        _ = installed.record(bundleIdentifier: "com.marker.here", displayName: "H", version: nil,
                             sourceName: nil, certificateID: nil, libraryItemID: nil)
        installed.reconcile(markersPresent: ["com.marker.here"])
        XCTAssertTrue(installed.apps[0].isConfirmed)
        DetectionMarker.release("com.marker.here")
    }
}
