import KosherSwift
import XCTest
@testable import ROYZmanimKit

/// A stored horizon is read in place: the same directions and times as from points in memory, and only a week of it held
/// (the Android app's HorizonMemoryTest).
final class HorizonMemoryTests: XCTestCase {
    private let names = ["horizon-jerusalem-point.json", "horizon-jerusalem-vantage.json", "horizon-telaviv-coast.json"]

    /// A horizon in memory, and the same one read in place.
    private func both(_ name: String) throws -> (HorizonSet, HorizonSet) {
        let horizon = try XCTUnwrap(HorizonReader.read(Fixtures.data(name)), name)
        return (horizon.set, try inPlace(horizon).set)
    }

    private func inPlace(_ h: StoredHorizonSet) throws -> StoredHorizonSet {
        try XCTUnwrap(PackedHorizon.unpack(try XCTUnwrap(PackedHorizon.pack(h))))
    }

    func testWhatIsWorkedOutOfAProfileIsTheSame() throws {
        for name in names {
            let (points, stored) = try both(name)
            XCTAssertEqual(points, stored, name)
            XCTAssertEqual(points.hashValue, stored.hashValue, name)
            for (p, q) in zip(points.points, stored.points) {
                for ev in SolarEvent.allCases {
                    guard let a = p.horizon(ev), let b = q.horizon(ev) else { XCTAssertNil(p.horizon(ev)); XCTAssertNil(q.horizon(ev)); continue }
                    XCTAssertNil(a.stored); XCTAssertNotNil(b.stored)
                    XCTAssertEqual(a.lowestTerrainM, b.lowestTerrainM)
                    XCTAssertEqual(a.floors.count, b.floors.count); XCTAssertEqual(a.floors.lowestM, b.floors.lowestM)
                    XCTAssertEqual(a.byAzimuth.order, b.byAzimuth.order); XCTAssertEqual(a.byAzimuth.azimuthDeg, b.byAzimuth.azimuthDeg)
                    XCTAssertEqual(a.carriesBase, b.carriesBase)
                    for eye in [p.height, p.height + 100] {
                        let x = a.extent(eyeM: eye), y = b.extent(eyeM: eye)
                        XCTAssertEqual([x.topM, x.farM, x.steepest], [y.topM, y.farM, y.steepest])
                    }
                    for i in a.indices {
                        XCTAssertEqual(a.azimuthDeg(at: i), b.azimuthDeg(at: i)); XCTAssertEqual(a.hasBaseCandidates(at: i), b.hasBaseCandidates(at: i))
                    }
                }
            }
        }
    }

    func testDirectionsOutOfOrderAreSortedAsTheyWere() {
        let p = HorizonProfile([350, -20, 10, 370, 5].map { HorizonPoint(azimuthDeg: $0, distanceKm: 1, heightM: 1) })
        XCTAssertEqual(p.byAzimuth.order, [4, 2, 3, 1, 0])
        XCTAssertEqual(p.byAzimuth.azimuthDeg, [5, 10, 10, 340, 350])
    }

    /// Through the year, the week held in memory and the days far from it.
    func testTheTimesAreTheSameReadInPlace() throws {
        let (points, stored) = try both(names[1])
        let geo = GeoLocation(locationName: "", latitude: 31.778, longitude: 35.235, elevation: 0, timeZone: TimeZone(identifier: "Asia/Jerusalem")!)
        let held = PlainDate(string: "2026-12-20")!
        stored.holdWeek(from: held, latitude: 31.778)
        let options = VisibleOptions(inversionCorrection: true)
        for day in [0, 5, 80, 170, 270] {
            let date = held.adding(days: day).localDate
            let a = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: nil), b = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: nil)
            XCTAssertEqual(a.getVisibleSunrise(date, geo, points, options).bitPattern, b.getVisibleSunrise(date, geo, stored, options).bitPattern, "day \(day)")
            XCTAssertEqual(a.getVisibleSunset(date, geo, points, options).bitPattern, b.getVisibleSunset(date, geo, stored, options).bitPattern, "day \(day)")
        }
    }

    func testOnlyTheWeeksDirectionsAreHeld() throws {
        let points: [HorizonPoint] = (0..<1200).map { (i: Int) -> HorizonPoint in
            let alternates: [[Double]]? = i % 3 == 0 ? [[6, Double(i / 30)]] : nil
            return HorizonPoint(azimuthDeg: Double(i) / 10 + 30, distanceKm: 5, heightM: Double(i), alternates: alternates)
        }
        let set = HorizonSet(mode: "point", points: [HorizonSetPoint(lat: 31.778, lon: 35.235, ground: 700, height: 702, sunrise: points)])
        let read = try inPlace(try XCTUnwrap(HorizonReader.read(try JSONEncoder().encode(set)))).set
        let profile = try XCTUnwrap(read.points[0].sunrise), directions = try XCTUnwrap(profile.stored)
        XCTAssertEqual(directions.heldCount, 0)
        read.holdWeek(from: PlainDate(string: "2026-12-20")!, latitude: 31.778)
        XCTAssertGreaterThan(directions.heldCount, 50)
        XCTAssertLessThan(directions.heldCount, 300)
        XCTAssertEqual(Array(profile), points)
        // another week in its place
        let winter = directions.heldCount
        read.holdWeek(from: PlainDate(string: "2027-06-20")!, latitude: 31.778)
        XCTAssertLessThan(directions.heldCount, 300, "not beside the \(winter) of before")
        XCTAssertEqual(Array(profile), points)
    }

    /// One that couldn't be written is used as it came, not the one of before that is still in the storage.
    func testAHorizonThatCannotBeWrittenIsStillUsed() throws {
        final class Full: RefractionCache, @unchecked Sendable {
            let kept = MemoryRefractionCache()
            var full = false
            func read(_ key: String) -> Data? { kept.read(key) }
            func write(_ key: String, _ data: Data) throws { if full { throw CocoaError(.fileWriteOutOfSpace) }; try kept.write(key, data) }
            func remove(_ key: String) { kept.remove(key) }
            func allKeys() -> [String] { kept.allKeys() }
        }
        let cache = Full(), store = RefractionStore(cache: cache), spot = RefractionStore.spot(31.778, 35.235)
        let set = try XCTUnwrap(HorizonReader.read(Fixtures.data(names[1]))), other = try XCTUnwrap(HorizonReader.read(Fixtures.data(names[0])))
        XCTAssertEqual(store.writeHorizon(spot, set, answer: Data(), checkedAt: 1).set, set.set)
        cache.full = true
        XCTAssertEqual(store.writeHorizon(spot, other, answer: Data(), checkedAt: 1).set, other.set)
    }

    /// Read in place from a file, a horizon outlives the file: another is put in its place, or it is removed.
    func testAHorizonOutlivesItsFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("horizon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileRefractionCache(directory: dir), store = RefractionStore(cache: cache), spot = RefractionStore.spot(31.778, 35.235)
        let set = try XCTUnwrap(HorizonReader.read(Fixtures.data(names[1]))), other = try XCTUnwrap(HorizonReader.read(Fixtures.data(names[0])))
        let read = store.writeHorizon(spot, set, answer: Data(), checkedAt: 1)
        XCTAssertNotNil(read.set.points.first?.sunrise?.stored)
        // the places it serves share it
        XCTAssertTrue(store.readHorizon(spot.id)?.horizon.set.points.first?.sunrise?.stored === read.set.points.first?.sunrise?.stored)
        let next = store.writeHorizon(spot, other, answer: Data(), checkedAt: 2)
        XCTAssertEqual(read.set, set.set)
        XCTAssertEqual(next.set, other.set)
        cache.remove(RefractionStore.key(.horizon, spot.id))
        XCTAssertEqual(next.set, other.set)
    }
}
