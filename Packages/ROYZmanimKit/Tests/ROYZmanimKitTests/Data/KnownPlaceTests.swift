import XCTest
@testable import ROYZmanimKit

final class KnownPlaceTests: XCTestCase {
    private let suite = "KnownPlaceTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func store(_ name: String, _ lat: Double, _ long: Double, _ zone: String, keys: (String, String, String, String)) {
        defaults.set(name, forKey: keys.0)
        defaults.set(lat, forKey: keys.1)
        defaults.set(long, forKey: keys.2)
        defaults.set(zone, forKey: keys.3)
    }

    private func storeDevice() {
        store("Great Neck", 40.8, -73.72, "America/New_York", keys: ("lastDeviceLocationName", "lastDeviceLat", "lastDeviceLong", "lastDeviceTimezone"))
    }

    private func storeLocation(_ n: Int, _ name: String) {
        store(name, 31.77, 35.21, "Asia/Jerusalem", keys: ("location\(n)", "location\(n)Lat", "location\(n)Long", "location\(n)Timezone"))
        defaults.set(true, forKey: "useLocation\(n)")
    }

    func testNothingStored() {
        XCTAssertNil(KnownPlace.saved(in: defaults))
        XCTAssertTrue(KnownPlace.followsDevice(defaults))
    }

    func testLastDeviceLocation() {
        storeDevice()
        XCTAssertEqual(KnownPlace.saved(in: defaults), KnownPlace(name: "Great Neck", latitude: 40.8, longitude: -73.72,
                                                                  timeZone: TimeZone(identifier: "America/New_York")!, followsDevice: true))
    }

    func testEveryChosenLocationWinsOverTheDevice() {
        storeDevice()
        for n in 1...5 {
            storeLocation(n, "Place \(n)")
            let place = KnownPlace.saved(in: defaults)
            XCTAssertEqual(place?.name, "Place \(n)")
            XCTAssertEqual(place?.timeZone.identifier, "Asia/Jerusalem")
            XCTAssertEqual(place?.followsDevice, false)
            XCTAssertFalse(KnownPlace.followsDevice(defaults))
            defaults.set(false, forKey: "useLocation\(n)")
        }
    }

    func testOrder() {
        store("Zip", 1, 1, "America/New_York", keys: ("locationName", "lat", "long", "timezone"))
        defaults.set(true, forKey: "useZipcode")
        XCTAssertEqual(KnownPlace.saved(in: defaults)?.name, "Zip")
        storeLocation(5, "Five")
        XCTAssertEqual(KnownPlace.saved(in: defaults)?.name, "Five")
        storeLocation(2, "Two")
        XCTAssertEqual(KnownPlace.saved(in: defaults)?.name, "Two")
        store("Advanced", 2, 2, "Europe/London", keys: ("advancedLN", "advancedLat", "advancedLong", "advancedTimezone"))
        defaults.set(true, forKey: "useAdvanced")
        XCTAssertEqual(KnownPlace.saved(in: defaults)?.name, "Advanced")
    }

    func testChosenPlaceWithoutCoordinatesIsNotTheDevice() {
        storeDevice()
        defaults.set(true, forKey: "useLocation1")
        XCTAssertNil(KnownPlace.saved(in: defaults))
    }

    func testPlaceOnTheEquatorOrMeridian() {
        store("Greenwich", 51.48, 0, "Europe/London", keys: ("lastDeviceLocationName", "lastDeviceLat", "lastDeviceLong", "lastDeviceTimezone"))
        XCTAssertEqual(KnownPlace.saved(in: defaults)?.latitude, 51.48)
    }

    func testMissingNameAndUnknownTimeZone() {
        defaults.set(40.8, forKey: "lastDeviceLat")
        defaults.set(-73.72, forKey: "lastDeviceLong")
        defaults.set("Nowhere/Nothing", forKey: "lastDeviceTimezone")
        let place = KnownPlace.saved(in: defaults)
        XCTAssertEqual(place?.name, "")
        XCTAssertEqual(place?.timeZone, .current)
    }
}
