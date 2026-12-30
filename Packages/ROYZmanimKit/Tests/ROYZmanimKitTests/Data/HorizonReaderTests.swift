import XCTest
@testable import ROYZmanimKit

/// A horizon read in one pass (HorizonReader) is exactly what decoding all of its JSON gives.
final class HorizonReaderTests: XCTestCase {
    /// As it was read before: through a tree of the whole answer.
    private func decoded(_ data: Data) -> StoredHorizonSet? {
        guard let answer = try? JSONValue.parse(data), var o = answer.object, let set = try? answer.decode(HorizonSet.self) else { return nil }
        if let points = o["points"]?.array {
            o["points"] = .array(points.map { p in
                guard var q = p.object else { return p }
                q["sunrise"] = nil; q["sunset"] = nil
                return .object(q)
            })
        }
        return StoredHorizonSet(header: .object(o), set: set)
    }

    private func assertSame(_ data: Data, _ name: String, isHorizon: Bool = true) {
        let a = HorizonReader.read(data), b = decoded(data)
        XCTAssertEqual(b != nil, isHorizon, name)
        XCTAssertEqual(a?.set, b?.set, name)
        XCTAssertEqual(a?.header, b?.header, name)
        // == takes -0.0 for 0.0
        func bits(_ h: StoredHorizonSet?) -> [UInt64] {
            var numbers: [Double] = []
            for point in h?.set.points ?? [] {
                for p in Array(point.sunrise ?? []) + Array(point.sunset ?? []) {
                    let single: [Double?] = [p.azimuthDeg, p.distanceKm, p.heightM, p.floorM, p.elevationDeg]
                    numbers += single.compactMap { $0 }
                    for pair in (p.alternates ?? []) + (p.baseCandidates ?? []) { numbers += pair }
                }
            }
            return numbers.map(\.bitPattern)
        }
        XCTAssertEqual(bits(a), bits(b), name)
        if isHorizon { XCTAssertEqual(HorizonReader.header(data), b?.header, name) }
    }

    func testReadsTheServersAnswersAsBefore() throws {
        for name in ["horizon-jerusalem-point.json", "horizon-jerusalem-vantage.json", "horizon-telaviv-coast.json"] {
            let data = Fixtures.data(name)
            assertSame(data, name)
            let spaced = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .prettyPrinted)
            assertSame(spaced, name + " with white space")
        }
    }

    private func horizon(_ profile: String, more: String = "") -> Data {
        Data(#"{"mode":"point","note":"a \"]}, b","points":[{"lat":1,"lon":2,"ground":0,"height":2,"sunrise":\#(profile)}]\#(more)}"#.utf8)
    }

    /// The server's packed form, as the website's own test has it (horizon-pack.test.mjs).
    func testPackedForm() throws {
        let columns = #""count":[2,1],"sunrise.azimuth":[6010,10],"sunrise.distance":[12345,-345],"sunrise.height":[152,-3],"sunrise.hasFloor":[1,0],"sunrise.floor":[-4],"sunrise.alternates.count":[3,0],"sunrise.alternates.distance":[1001,1],"sunrise.alternates.height":[55,-60],"sunset.azimuth":[24000],"sunset.distance":[2000],"sunset.height":[0],"sunset.hasFloor":[1],"sunset.floor":[0],"sunset.alternates.count":[0],"sunset.alternates.distance":[],"sunset.alternates.height":[]"#
        let bases = #","sunrise.baseCandidates.count":[0,1],"sunrise.baseCandidates.distance":[],"sunrise.baseCandidates.height":[],"sunset.baseCandidates.count":[2],"sunset.baseCandidates.distance":[30500],"sunset.baseCandidates.height":[12]"#
        func answer(_ columns: String, packed: Int = 1) -> Data {
            Data(#"{"mode":"vantage","fullHorizons":true,"packed":\#(packed),"id":"abc","hasBase":true,"area":null,"points":[{"lat":40,"lon":-74,"ground":5,"height":6.8,"wins":{}}],"columns":{\#(columns)}}"#.utf8)
        }
        let set = try XCTUnwrap(HorizonReader.read(answer(columns + bases))).set, p = set.points[0]
        XCTAssertEqual(p.sunrise, [HorizonPoint(azimuthDeg: 60.1, distanceKm: 12.345, heightM: 15.2, alternates: [[1.001, 5.5], [1.002, -0.5]], floorM: -0.4),
                                   HorizonPoint(azimuthDeg: 60.2, distanceKm: 12, heightM: 14.9, baseCandidates: [])])
        XCTAssertEqual(p.sunset, [HorizonPoint(azimuthDeg: 240, distanceKm: 2, heightM: 0, floorM: 0, baseCandidates: [[30.5, 1.2]])])
        XCTAssertEqual(set.id, "abc"); XCTAssertEqual(p.height, 6.8); XCTAssertTrue(set.carriesBase); XCTAssertNotEqual(set.baseLeftOut, true)
        let bare = try XCTUnwrap(HorizonReader.read(answer(columns))).set
        XCTAssertEqual(bare.baseLeftOut, true, "without base candidates: known to have been left out")
        XCTAssertTrue(bare.carriesBase)
        XCTAssertNil(bare.points[0].sunset?[0].baseCandidates)
        XCTAssertNil(HorizonReader.read(answer(columns, packed: 2)), "a later form: refused")
    }

    func testUnusualProfiles() {
        for p in ["null", "[]", #"[{"azimuthDeg":90,"elevationDeg":1.5}]"#, #"[{"azimuthDeg":9e1,"heightM":-0.0,"distanceKm":1.25E-2}]"#,
                  #"[{"azimuthDeg":90.12345678901234567,"heightM":null,"other":{"a":[1,"]"]}}]"#, #"[{"azimuthDeg":90,"alternates":[[0.0,1],[-0.0,1]],"baseCandidates":[[-0.0,1],[0.0,1]]}]"#,
                  #"[{"azimuthDeg":90,"alternates":[[1,2,3],[]],"floorM":-420.3}]"#, #"[{"\u0061zimuthDeg":90}]"#] { assertSame(horizon(p), p) }
        assertSame(horizon("[]", more: #","fullHorizons":true,"area":{"id":"x","name":"\u05d0","bbox":[1,2,3,4]}"#), "members after the points")
    }

    func testWhatIsNotAHorizonIsRefused() {
        for p in [#"[{"heightM":3}]"#, #"[{"azimuthDeg":"90"}]"#, "[1]", "{}", "3", #"[{"azimuthDeg":90}"#, #"[{"azimuthDeg":}]"#, #"[{"azimuthDeg":0190}]"#] {
            assertSame(horizon(p), p, isHorizon: false)
        }
        for t in ["", "[]", "null", "{", "{}", #"{"mode":"point"}"#, #"{"mode":"point","points":null}"#, #"{"mode":"point","points":[3]}"#, #"{"mode":"point","points":[]} x"#] {
            assertSame(Data(t.utf8), t, isHorizon: false)
        }
        let whole = horizon(#"[{"azimuthDeg":90.5,"distanceKm":4.2,"heightM":70.1,"alternates":[[5,12.5]]}]"#)
        for n in 0..<whole.count { XCTAssertNil(HorizonReader.read(whole.prefix(n)), "cut at \(n)") }
    }

    /// One the store can't pack is kept as JSON and read back.
    func testStoredAsJSON() throws {
        let data = horizon(#"[{"azimuthDeg":90,"elevationDeg":1.5}]"#), spot = RefractionStore.spot(1, 2)
        let store = RefractionStore(cache: MemoryRefractionCache()), h = try XCTUnwrap(HorizonReader.read(data))
        store.writeHorizon(spot, h, answer: data, checkedAt: 1798000000123)
        let read = try XCTUnwrap(store.readHorizon(spot.id))
        XCTAssertNotNil(read.jsonSize)
        XCTAssertEqual(read.horizon.set, h.set)
        XCTAssertEqual(read.horizon.header, h.header)
        XCTAssertEqual(read.checkedAt, 1798000000123)
    }
}
