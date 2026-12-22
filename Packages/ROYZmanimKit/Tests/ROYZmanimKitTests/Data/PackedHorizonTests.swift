import XCTest
@testable import ROYZmanimKit

/// The stored form of a horizon (PackedHorizon) gives back exactly what the server's JSON says.
final class PackedHorizonTests: XCTestCase {
    private func horizon(_ data: Data) throws -> StoredHorizonSet { try XCTUnwrap(StoredHorizonSet(answer: try JSONValue.parse(data))) }

    private let fixtures = ["horizon-jerusalem-point.json", "horizon-jerusalem-vantage.json", "horizon-telaviv-coast.json"].map { ($0, Fixtures.data($0)) }

    func testGivesBackTheServersNumbers() throws {
        for (name, data) in fixtures {
            let h = try horizon(data)
            let packed = try XCTUnwrap(PackedHorizon.pack(h), name)
            XCTAssertTrue(PackedHorizon.isPacked(packed))
            let back = try XCTUnwrap(PackedHorizon.unpack(packed), name)
            XCTAssertEqual(back.set, h.set, name)
            XCTAssertEqual(back.header, h.header, name)
            XCTAssertEqual(PackedHorizon.header(packed), h.header, name)
            XCTAssertLessThan(packed.count, data.count, name)
        }
    }

    private func small(_ height: String) throws -> StoredHorizonSet {
        try horizon(Data("""
        {"mode":"vantage","terrain":{"algo":3,"fine":"a"},"area":{"id":"x","name":"X","bbox":[1,2,3,4]},"points":[{"lat":31.78,"lon":35.21,"ground":1.5,"height":1.8,
        "base":{"n":2},"wins":{"sunrise":[[60.5,120.25]]},"sunrise":[{"azimuthDeg":90.0,"distanceKm":4.266,"heightM":\(height),"floorM":-420.3,"alternates":[[5.0,12.5]],
        "baseCandidates":[[5.0,12.5]]},{"azimuthDeg":90.1,"distanceKm":4.27,"heightM":3.0,"baseCandidates":[]}],"sunset":null}]}
        """.utf8))
    }

    func testKeepsMinusZeroMissingAndEmptyLists() throws {
        let h = try small("-0.0")
        let back = try XCTUnwrap(PackedHorizon.unpack(try XCTUnwrap(PackedHorizon.pack(h))))
        XCTAssertEqual(back.set, h.set)
        XCTAssertEqual(back.set.points[0].sunrise?[0].heightM?.sign, .minus)
        XCTAssertNil(back.set.points[0].sunrise?[1].alternates)
        XCTAssertEqual(back.set.points[0].sunrise?[1].baseCandidates, [])
        XCTAssertNil(back.set.points[0].sunset)
    }

    func testANumberItCannotHoldExactlyIsNotPacked() throws {
        for v in ["70.12345", "3000000.0"] { XCTAssertNil(PackedHorizon.pack(try small(v)), v) }
        let measured = try horizon(Data(#"{"mode":"point","points":[{"lat":1,"lon":2,"ground":0,"height":2,"sunrise":[{"azimuthDeg":90,"elevationDeg":1.5}]}]}"#.utf8))
        XCTAssertNil(PackedHorizon.pack(measured))
    }

    func testDamagedDataAreNotRead() throws {
        let packed = try XCTUnwrap(PackedHorizon.pack(try small("70.1")))
        for i in packed.indices { var d = packed; d[i] = d[i] &+ 1; XCTAssertNil(PackedHorizon.unpack(d), "byte \(i)") }
        for n in 0..<packed.count { XCTAssertNil(PackedHorizon.unpack(packed.prefix(n)), "cut at \(n)") }
    }

    // ── in the store ──

    private let spot = RefractionStore.spot(31.78, 35.21)
    private let key = RefractionStore.key(.horizon, RefractionStore.placeId(31.78, 35.21))

    /// A horizon an older version stored as JSON is used, packed once, and keeps the time its terrain was checked.
    func testAHorizonStoredAsJSONIsPacked() throws {
        let json = fixtures[0].1
        let cache = MemoryRefractionCache()
        let old = Data(#"{"horizon":"#.utf8) + json + Data(#","terrainCheckedAt":1234}"#.utf8)
        let store = RefractionStore(cache: cache)
        store.writeForPlace(spot, .horizon, old, cell: .set(.object(["terrain": .string(RefractionStore.terrainVersion), "bbox": .null])))
        let read = try XCTUnwrap(store.readHorizon(spot.id))
        XCTAssertEqual(read.checkedAt, 1234)
        XCTAssertEqual(read.jsonSize, old.count)
        store.packHorizon(spot.id, read)
        let again = try XCTUnwrap(store.readHorizon(spot.id))
        XCTAssertNil(again.jsonSize, "packed")
        XCTAssertEqual(again.checkedAt, 1234)
        XCTAssertEqual(again.horizon.set, read.horizon.set)
        store.horizonChecked(spot.id, at: 5678)
        XCTAssertEqual(store.readHorizon(spot.id)?.checkedAt, 5678)
        XCTAssertEqual(store.placesFor(31.78, 35.21).horizon, spot)
    }

    /// Another horizon stored while the old one was being packed is kept.
    func testPackingDoesNotReplaceANewerHorizon() throws {
        let f = fixtures
        let cache = MemoryRefractionCache()
        let store = RefractionStore(cache: cache)
        store.writeForPlace(spot, .horizon, Data(#"{"horizon":"#.utf8) + f[0].1 + Data("}".utf8), cell: .keep)
        let read = try XCTUnwrap(store.readHorizon(spot.id))
        let newer = try JSONValue.parse(f[1].1)
        store.writeHorizon(spot, try XCTUnwrap(StoredHorizonSet(answer: newer)), answer: newer, checkedAt: 1)
        let stored = cache.read(key)
        store.packHorizon(spot.id, read)
        XCTAssertEqual(cache.read(key), stored)
    }
}
