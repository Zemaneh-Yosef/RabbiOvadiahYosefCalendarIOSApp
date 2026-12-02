import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The base level (item 14): getBaseLevelFromSet over the server's sets, getBaseLevel on synthetic candidates, and the
/// elevated time ROYZmanim.baseLevelDay then computes from it.
final class BaseLevelTests: XCTestCase {
    let fx = Fixtures.json("astro-baselevel.json")

    func compare(_ got: SetBaseLevel?, _ e: J, _ what: String) {
        guard let g = got else { XCTAssertTrue(e.isNull, "\(what): expected \(e.v.map { "\($0)" } ?? "nil"), got nil"); return }
        XCTAssertFalse(e.isNull, "\(what): expected nil")
        assertClose(g.baseM, e["baseM"].d, 1e-6, "base level m", "\(what) baseM")
        assertClose(g.aboveM, e["aboveM"].d, 1e-6, "base level m", "\(what) aboveM")
        assertClose(g.eyeM, e["eyeM"].d, 0, "base level m", "\(what) eyeM")
        assertClose(g.horizonKm, e["horizonKm"].d, 0, "base level km", "\(what) horizonKm")
        assertClose(g.apparentDeg, e["apparentDeg"].d, 1e-6, "base level deg", "\(what) apparentDeg")
        assertClose(g.fromKm, e["fromKm"].d, 1e-12, "base level km", "\(what) fromKm")
    }

    func testFromSet() {
        let sets = ["vantage": Fixtures.horizon("horizon-jerusalem-vantage.json"), "coast": Fixtures.horizon("horizon-telaviv-coast.json")]
        let places: [String: (Double, Double, String)] = ["Jerusalem": (31.778, 35.235, "Asia/Jerusalem"), "Tel Aviv": (32.08, 34.768, "Asia/Jerusalem")]
        for r in fx["fromSet"].array {
            let (lat, lon, tz) = places[r["place"].s]!
            let geo = GeoLocation(locationName: r["place"].s, latitude: lat, longitude: lon, elevation: r["elevation"].d, timeZone: TimeZone(identifier: tz)!)
            let calc = TestAir.calc(geo, r["air"].s)
            let d = TestAir.date(r["date"].s)
            let ev = SolarEvent(rawValue: r["event"].s)!
            let what = "\(r["set"].s) \(r["elevation"].d) \(r["air"].s) \(r["date"].s) \(ev)"
            let sea = ev == .sunrise ? calc.getSunrises(d, geo).seaLevel : calc.getSunsets(d, geo).seaLevel
            assertClose(sea, r["seaLevelMs"].d, 1, "epoch ms", what)
            let az = calc.solarAzimuth(epochMs: JS.round(sea), geoLocation: geo)
            assertClose(az, r["azimuth"].d, 1e-6, "base level deg", "\(what) azimuth")
            let b = calc.getBaseLevelFromSet(d, geo, sets[r["set"].s]!, ev, azimuthDeg: r["azimuth"].d)
            compare(b, r["base"], what)
            if let b = b, !r["listedUtc"].isNull {
                let lift = max(0, -min(b.eyeM, b.baseM))
                let g = GeoLocation(locationName: r["place"].s, latitude: lat, longitude: lon, elevation: b.eyeM + lift, timeZone: TimeZone(identifier: tz)!)
                g.setHorizonElevationAtSunrise(horizonElevationAtSunrise: min(b.baseM, b.eyeM) + lift)
                g.setHorizonElevationAtSunset(horizonElevationAtSunset: min(b.baseM, b.eyeM) + lift)
                let utc = ev == .sunrise ? calc.getUTCSunrise(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true)
                    : calc.getUTCSunset(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true)
                assertClose(utc * 3600, r["listedUtc"].d * 3600, 1, "base-level elevated time s", what)
            }
        }
    }

    func testDirect() {
        let cands = fx["candidates"].array.map { $0.array.map { $0.doubles } }
        for r in fx["direct"].array {
            let eye = r["eye"].d
            let geo = GeoLocation(locationName: "Jerusalem", latitude: 31.778, longitude: 35.235, elevation: max(0, eye), timeZone: TimeZone(identifier: "Asia/Jerusalem")!)
            let calc = TestAir.calc(geo, r["air"].s)
            let b = calc.getBaseLevel(TestAir.date("2026-03-20"), geo, cands[r["candidates"].i], .sunrise, ObserverHeight(heightM: eye, groundM: r["ground"].d))
            let e = r["base"]
            let what = "cands \(r["candidates"].i) \(r["air"].s) eye \(eye)"
            guard let g = b else { XCTAssertTrue(e.isNull, what); continue }
            assertClose(g.baseM, e["baseM"].d, 1e-6, "base level m", "\(what) baseM")
            assertClose(g.aboveM, e["aboveM"].d, 1e-6, "base level m", "\(what) aboveM")
            assertClose(g.horizonKm, e["horizonKm"].d, 0, "base level km", "\(what) horizonKm")
            assertClose(g.apparentDeg, e["apparentDeg"].d, 1e-6, "base level deg", "\(what) apparentDeg")
        }
    }
}
