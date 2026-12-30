import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// atmosphere-guard.js verdicts, climate-envelope.js, monthlyClimate / chainProviders, sunset-air.js.
final class GuardTests: XCTestCase {
    let fx = Fixtures.json("astro-guard.json")
    let jerusalem = ProviderPlace(latitude: 31.778, longitude: 35.235, elevation: 754)

    func testSpecs() throws {
        for c in fx["specs"].array {
            let spec = try c["spec"].decode(AtmosphereSpec.self)
            let p = AtmosphereGuard.specProblem(spec)
            XCTAssertEqual(p == nil, c["problem"].isNull, "\(c["spec"].v.map { "\($0)" }?.prefix(160) ?? ""): \(p ?? "nil") vs \(c["problem"].s)")
        }
        for c in fx["ground"].array {
            let spec = try c["spec"].decode(AtmosphereSpec.self)
            assertClose(AtmosphereGuard.groundTemperature(spec), c["t"].d, 0, "guard", "groundT")
            assertClose(AtmosphereGuard.groundHeight(spec, jerusalem), c["h"].d, 0, "guard", "groundH")
        }
        for c in fx["aods"].array { XCTAssertEqual(AtmosphereGuard.plausibleAod(c["v"].d) == nil, c["ok"].isNull, "aod \(c["v"].d)") }
        for c in fx["series"].array {
            let s = c["values"].doubles.enumerated().map { AtmosphereGuard.SeriesValue(start: Double($0.offset) * 3600, end: Double($0.offset + 1) * 3600, value: $0.element) }
            let kept = AtmosphereGuard.cleanSeries(s, AtmosphereGuard.SeriesKind(rawValue: c["kind"].s)!).map { $0.value }
            XCTAssertEqual(kept, c["kept"].doubles, c["kind"].s)
        }
    }

    func testHorizonVerdicts() throws {
        let point = Fixtures.horizon("horizon-jerusalem-point.json"), coast = Fixtures.horizon("horizon-telaviv-coast.json")
        var far = point; far.points[0].lat += 0.1
        var steep = point, ridges = Array(point.points[0].sunrise!)
        ridges[3].heightM = 4000; ridges[3].distanceKm = 1.0
        steep.points[0].sunrise = HorizonProfile(ridges)
        var inArea = point; inArea.area = try J(.object(["id": .string("x"), "name": .string("Area"), "bbox": .array([31.7, 35.1, 31.85, 35.3].map { .number($0) })])).decode(AreaInfo.self)
        var outArea = point; outArea.area = try J(.object(["id": .string("y"), "name": .string("Elsewhere"), "bbox": .array([32.7, 35.1, 32.85, 35.3].map { .number($0) })])).decode(AreaInfo.self)
        let cases: [String: (HorizonSet, Double, Double)] = ["point": (point, 31.778, 35.235), "coast": (coast, 32.08, 34.768), "far": (far, 31.778, 35.235),
            "steep": (steep, 31.778, 35.235), "inArea": (inArea, 31.778, 35.235), "outArea": (outArea, 31.778, 35.235), "wrongPlace": (point, 32.08, 34.768)]
        for c in fx["horizons"].array {
            let (set, lat, lon) = cases[c["name"].s]!
            let p = AtmosphereGuard.horizonProblem(set, lat, lon)
            XCTAssertEqual(p == nil, c["problem"].isNull, "\(c["name"].s): \(p ?? "nil") vs \(c["problem"].s)")
        }
    }

    func testEnvelopeAndAnomalies() throws {
        let store = ClimateEnvelopeStore.shared
        for c in fx["anomaliesNormal"].array {
            let spec = try c["spec"].decode(AtmosphereSpec.self)
            let p = AtmosphereGuard.anomalyProblem(spec, month: 3, place: jerusalem, normalC: c["normal"].d)
            XCTAssertEqual(p == nil, c["problem"].isNull, "normal \(c["normal"].d): \(p ?? "nil")")
        }
        for c in fx["cells"].array { XCTAssertEqual(ClimateEnvelopeStore.cellId(c["lat"].d, c["lon"].d), c["id"].s) }
        store.set(try fx["envelope"].decode(ClimateEnvelope.self))
        defer { store.removeAll() }
        for c in fx["anomaliesEnvelope"].array {
            let spec = try c["spec"].decode(AtmosphereSpec.self)
            let p = AtmosphereGuard.anomalyProblem(spec, month: c["month"].i, place: jerusalem)
            XCTAssertEqual(p == nil, c["problem"].isNull, "envelope \(c["month"].i): \(p ?? "nil") vs \(c["problem"].s)")
        }
        for c in fx["envelopeAt"].array {
            let a = c["args"].doubles
            let r = store.envelopeAt(a[0], a[1], Int(a[2]), a[3])
            if c["range"].isNull { XCTAssertNil(r) } else {
                assertClose(r?.0 ?? .nan, c["range"][0].d, 1e-12, "guard", "envelope lo"); assertClose(r?.1 ?? .nan, c["range"][1].d, 1e-12, "guard", "envelope hi")
            }
        }
    }

    func testProviders() throws {
        let normals = try fx["normals"].decode(ClimateNormals.self)
        var withDew = normals
        withDew.pressureMb = 925
        withDew.sunriseDewC = [2, 2, 3, 5, 8, 11, 14, 15, 13, 10, 6, 3]
        withDew.sunsetDewC = [4, 4, 5, 6, 9, 12, 15, 16, 14, 11, 7, 5]
        let mc = MonthlyClimateProvider(withDew)!
        for c in fx["monthly"].array {
            let s = mc.atmosphere(on: PlainDate(string: c["date"].s)!, event: SolarEvent(rawValue: c["event"].s)!, at: nil)!
            let e = try c["spec"].decode(AtmosphereSpec.self)
            assertClose(s.temperatureC!, e.temperatureC!, 1e-12, "provider", "T \(c["date"].s)")
            assertClose(s.dewPointC!, e.dewPointC!, 1e-12, "provider", "Td \(c["date"].s)")
            XCTAssertEqual(s.pressureMb, e.pressureMb); XCTAssertEqual(s.heightM, e.heightM); XCTAssertEqual(s.source, e.source)
        }
        let pathInversion = TestAir.specs["inversion"]!
        let bad = ClosureAtmosphereProvider { _, _, _ in .surface(temperatureC: 400) }
        let anomalous = ClosureAtmosphereProvider { _, _, _ in .surface(temperatureC: 58, source: "forecast") }
        let nothing = ClosureAtmosphereProvider { _, _, _ in nil }
        let mcPlain = MonthlyClimateProvider(normals)!
        let chains: [String: AtmosphereProvider] = [
            "forecast first": ChainedAtmosphereProvider(ClosureAtmosphereProvider { _, _, _ in .surface(temperatureC: 14, source: "forecast") }, mcPlain),
            "bad then normals": ChainedAtmosphereProvider(bad, mcPlain),
            "anomalous then normals": ChainedAtmosphereProvider(nothing, anomalous, mcPlain),
            "anomalous with envelope": ChainedAtmosphereProvider(anomalous),
            "path then normals": ChainedAtmosphereProvider(ClosureAtmosphereProvider { _, _, _ in pathInversion }, mcPlain),
            "all bad": ChainedAtmosphereProvider(bad, nothing),
        ]
        // the generator loaded its envelope before the chains
        ClimateEnvelopeStore.shared.set(try fx["envelope"].decode(ClimateEnvelope.self))
        defer { ClimateEnvelopeStore.shared.removeAll() }
        for c in fx["chains"].array {
            let p = chains[c["name"].s]!
            for (key, date, ev) in [("sunrise", "2026-03-20", SolarEvent.sunrise), ("sunset", "2026-07-20", .sunset)] {
                let got = p.atmosphere(on: PlainDate(string: date)!, event: ev, at: jerusalem)
                let e = c[key]
                if e.isNull { XCTAssertNil(got, c["name"].s); continue }
                let exp = try e.decode(AtmosphereSpec.self)
                XCTAssertEqual(got?.isPath, exp.isPath, c["name"].s)
                if !exp.isPath { assertClose(got?.temperatureC ?? .nan, exp.temperatureC!, 1e-12, "provider", c["name"].s) }
            }
        }
    }

    func testSunsetAir() throws {
        for c in fx["sunsetAir"].array {
            let prof = try c["profile"].decode(PathProfile.self)
            let out = SunsetAir.correctColumn(prof, model: c["model"].s)
            let e = try c["out"].decode(PathProfile.self)
            XCTAssertEqual(out.levels.count, e.levels.count, "\(c["model"].s) \(c["i"].i)")
            for (a, b) in zip(out.levels, e.levels) {
                assertClose(a.h, b.h, 1e-12, "sunset air", "h"); assertClose(a.t, b.t, 1e-12, "sunset air", "t"); assertClose(a.p, b.p, 1e-9, "sunset air", "p")
            }
        }
    }
}
