import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// Sea-level and elevated sunrise / sunset under standard air and synthetic atmospheres (items 1-3, 6, 8, 9, 11, 13).
final class RiseSetTests: XCTestCase {
    let fx = Fixtures.json("astro-riseset.json")

    /// UTC hours compared in seconds.
    func hours(_ got: Double, _ exp: Double, _ cat: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if exp.isNaN || got.isNaN { assertClose(got, exp, 0, cat, what, file: file, line: line); return }
        var d = got - exp
        if d > 12 { d -= 24 } else if d < -12 { d += 24 }
        assertClose(exp + d * 3600, exp, 1.0, cat, what, file: file, line: line)
    }

    func testSunriseSunset() {
        let places = Dictionary(uniqueKeysWithValues: fx["places"].array.map { ($0["name"].s, $0) })
        var calcs: [String: (GeoLocation, ROYSPACalculator)] = [:]
        for c in fx["cases"].array {
            let p = places[c["place"].s]!
            let key = "\(c["place"].s)|\(c["air"].s)|\(c["settings"]["humidity"].b)|\(c["settings"]["realHeights"].bOpt ?? true)"
            let (geo, calc) = calcs[key] ?? {
                let g = TestAir.geo(p)
                let x = (g, TestAir.calc(g, c["air"].s, c["settings"]))
                calcs[key] = x
                return x
            }()
            let d = TestAir.date(c["date"].s)
            let what = "\(key) \(c["date"].s)"
            hours(calc.getUTCSunrise(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: false), c["sunriseSea"].d, "sunrise/sunset s", "\(what) sunriseSea")
            hours(calc.getUTCSunrise(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: true), c["sunriseElev"].d, "sunrise/sunset s", "\(what) sunriseElev")
            hours(calc.getUTCSunset(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: false), c["sunsetSea"].d, "sunrise/sunset s", "\(what) sunsetSea")
            hours(calc.getUTCSunset(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: true), c["sunsetElev"].d, "sunrise/sunset s", "\(what) sunsetElev")
            hours(calc.getUTCSunrise(localDate: d, geoLocation: geo, zenith: 106.1, adjustForElevation: false), c["alos"].d, "twilight/noon s", "\(what) alos")
            hours(calc.getUTCSunset(localDate: d, geoLocation: geo, zenith: 96, adjustForElevation: false), c["tzet"].d, "twilight/noon s", "\(what) tzet")
            hours(calc.getUTCNoon(localDate: d, geoLocation: geo), c["noon"].d, "twilight/noon s", "\(what) noon")
            hours(calc.getUTCMidnight(localDate: d, geoLocation: geo), c["midnight"].d, "twilight/noon s", "\(what) midnight")
            hours(calc.getTimeAtAzimuth(localDate: d, geoLocation: geo, azimuth: 90), c["az90"].d, "twilight/noon s", "\(what) az90")
            let r = calc.getSunrises(d, geo), s = calc.getSunsets(d, geo)
            assertClose(r.seaLevel, c["sunrises"]["seaLevel"].d, 1000, "epoch ms", "\(what) sunrises.seaLevel")
            assertClose(r.elevated, c["sunrises"]["elevated"].d, 1000, "epoch ms", "\(what) sunrises.elevated")
            assertClose(s.seaLevel, c["sunsets"]["seaLevel"].d, 1000, "epoch ms", "\(what) sunsets.seaLevel")
            assertClose(s.elevated, c["sunsets"]["elevated"].d, 1000, "epoch ms", "\(what) sunsets.elevated")
            if !c["baseSunrise"].isNull || !c["baseSunset"].isNull {
                let g2 = TestAir.geo(p)
                let e = p["elevation"].d
                g2.setHorizonElevationAtSunrise(horizonElevationAtSunrise: e * 0.4)
                g2.setHorizonElevationAtSunset(horizonElevationAtSunset: e * 0.9)
                hours(calc.getUTCSunrise(localDate: d, geoLocation: g2, zenith: 90, adjustForElevation: true), c["baseSunrise"].d, "sunrise/sunset s", "\(what) baseSunrise")
                hours(calc.getUTCSunset(localDate: d, geoLocation: g2, zenith: 90, adjustForElevation: true), c["baseSunset"].d, "sunrise/sunset s", "\(what) baseSunset")
            }
        }
    }

    func testKosherJavaModelAndDepression() {
        let places = Dictionary(uniqueKeysWithValues: fx["places"].array.map { ($0["name"].s, $0) })
        for c in fx["kosherjava"].array {
            let geo = TestAir.geo(places[c["place"].s]!)
            let calc = ROYSPACalculator(refractionArcmin: 35, elevationModel: .kosherjava)
            calc.configureForLocation(geo)
            let d = TestAir.date(c["date"].s)
            hours(calc.getUTCSunrise(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: true), c["sunriseElev"].d, "sunrise/sunset s", "kj \(c["place"].s)")
            hours(calc.getUTCSunset(localDate: d, geoLocation: geo, zenith: 90, adjustForElevation: true), c["sunsetElev"].d, "sunrise/sunset s", "kj \(c["place"].s)")
        }
        let calc = ROYSPACalculator()
        calc.configureForLocation(TestAir.geo(fx["places"][0]))
        for c in fx["depression"].array {
            assertClose(calc.getHorizonDepression(c["h"].d), c["std"].d, 1e-9, "depression deg", "\(c["h"].d)")
            assertClose(calc.getObservedDip(c["h"].d), c["dip"].d, 1e-9, "depression deg", "dip \(c["h"].d)")
        }
    }
}
