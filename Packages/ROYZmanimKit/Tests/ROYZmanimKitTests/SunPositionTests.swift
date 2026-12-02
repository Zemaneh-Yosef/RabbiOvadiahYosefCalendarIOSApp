import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The Sun's apparent place (item 11): Delta-T, nutation, VSOP87D, sidereal time, SPA's topocentric reduction.
final class SunPositionTests: XCTestCase {
    let fx = Fixtures.json("astro-sun.json")

    func testDeltaTNutationAndCoordinates() {
        let calc = ROYSPACalculator()
        for c in fx["cases"].array {
            let jd = c["jd"].d
            assertClose(DeltaT.deltaT(jd), c["deltaT"].d, 1e-9, "deltaT s", "\(jd)")
            assertClose(DeltaT.ut1MinusUtc(jd), c["ut1MinusUtc"].d, 1e-9, "ut1-utc s", "\(jd)")
            let n = Nutation.nutation((jd - 2451545) / 36525)
            assertClose(n.dpsi, c["nutation"][0].d, 1e-9, "nutation arcsec", "\(jd)")
            assertClose(n.deps, c["nutation"][1].d, 1e-9, "nutation arcsec", "\(jd)")
            let sc = calc.solarCoords(jd)
            for i in 0..<6 { assertClose(sc[i], c["coords"][i].d, i == 4 ? 1e-12 : 1e-8, "solarCoords deg", "\(jd)[\(i)]") }
            assertClose(calc.equationOfTime(jd), c["eot"].d, 1e-8, "eot min", "\(jd)")
            for (key, lat, lon, el) in [("topoJerusalem", 31.778, 35.235, 754.0), ("topoTromso", 69.6492, 18.9553, 10.0)] {
                let t = calc.topocentric(jd, lat, lon, el)
                for i in 0..<3 { assertClose(t[i], c[key][i].d, 1e-6, "topocentric deg", "\(key) \(jd)[\(i)]") }
            }
        }
    }

    func testDeltaTSettings() {
        let o = ROYSPACalculator(); o.setDeltaTOverride(deltaTSeconds: 67)
        let off = ROYSPACalculator(); off.setApplyDeltaT(applyDeltaT: false)
        for c in fx["settings"].array {
            let jd = c["jd"].d
            let a = o.solarCoords(jd), b = off.solarCoords(jd)
            for i in 0..<6 {
                assertClose(a[i], c["override67"][i].d, 1e-8, "solarCoords deg", "override \(jd)[\(i)]")
                assertClose(b[i], c["off"][i].d, 1e-8, "solarCoords deg", "off \(jd)[\(i)]")
            }
        }
    }

    func testElevationAndAzimuthAtInstants() {
        let calc = ROYSPACalculator()
        let g = GeoLocation(locationName: "x", latitude: 31.778, longitude: 35.235, elevation: 754, timeZone: TimeZone(identifier: "UTC")!)
        for c in fx["instants"].array {
            let date = Date(timeIntervalSince1970: c["ms"].d / 1000)
            assertClose(calc.getSolarElevation(date: date, geoLocation: g), c["elevation"].d, 1e-6, "topocentric deg", "elev \(c["ms"].d)")
            assertClose(calc.getSolarAzimuth(date: date, geoLocation: g), c["azimuth"].d, 1e-6, "topocentric deg", "az \(c["ms"].d)")
        }
    }
}
