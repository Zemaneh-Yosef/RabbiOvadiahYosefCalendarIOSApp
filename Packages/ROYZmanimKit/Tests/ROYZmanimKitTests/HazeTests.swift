import XCTest
@testable import ROYZmanimKit

/// Star nightfall and the haze delay (star-nightfall.js).
final class HazeTests: XCTestCase {
    let fx = Fixtures.json("astro-haze.json")

    func testHazeDelay() {
        for c in fx["delays"].array {
            let d = PlainDate(string: c["date"].s)!
            let o = StarNightfall.Options(aod: c["aod"].d, blpCdM2: c["blpCdM2"].dOpt, elevationM: c["elevationM"].d)
            let r = StarNightfall.hazeDelay(d, c["lat"].d, c["lon"].d, aod: c["aod"].d, aodRef: c["aodRef"].d, options: o)
            let what = "\(c["lat"].d) \(c["date"].s) aod \(c["aod"].d)/\(c["aodRef"].d) blp \(c["blpCdM2"].dOpt ?? 0)"
            XCTAssertEqual(r.status.rawValue, c["delay"]["status"].s, what)
            assertClose(r.ms, c["delay"]["ms"].d, 1, "haze delay ms", what)
        }
    }

    func testNightfall() {
        for c in fx["nightfall"].array {
            let o = c["options"]
            let opts = StarNightfall.Options(aod: o["aod"].d, skyAod: o["skyAod"].dOpt, blpCdM2: o["blpCdM2"].dOpt,
                                             stars: o["stars"].sOpt.flatMap(StarClass.init(rawValue:)), together: o["together"].bOpt,
                                             nearDeg: o["nearDeg"].dOpt, elevationM: o["elevationM"].dOpt, marginMag: o["marginMag"].dOpt)
            let r = StarNightfall.starNightfall(PlainDate(string: c["date"].s)!, c["lat"].d, c["lon"].d, opts)
            let what = "\(c["lat"].d) \(c["date"].s) \(o.v.map { "\($0)" } ?? "")"
            assertClose(r.ms, c["result"]["ms"].d, 1, "nightfall ms", what)
            XCTAssertEqual(r.reached, c["result"]["reached"].b, what)
        }
    }

    func testPieces() throws {
        let m = fx["misc"]
        for (k, h) in [0.0, 500, 1500, 3000].enumerated() { assertClose(StarNightfall.defaultAod(h), m["defaultAod"][k].d, 1e-12, "haze misc", "defaultAod \(h)") }
        for (k, a) in [(0.0, 0.0, -6.0), (10, 30, -9), (45, 100, -12), (80, 170, -3), (90, 0, -15), (5, 5, 2), (100, 190, -20)].enumerated() {
            let v = StarNightfall.twilightLuminance(a.0, a.1, a.2), e = m["twilight"][k].d
            assertClose(v / e, 1, 1e-12, "haze misc", "twilight \(k)")
        }
        for s in m["sunAltAz"].array {
            let (alt, az) = StarNightfall.sunAltAz(s["ms"].d, 31.778, 35.235)
            assertClose(alt, s["v"][0].d, 1e-9, "sun alt/az deg", "alt"); assertClose(az, s["v"][1].d, 1e-9, "sun alt/az deg", "az")
        }
        let date = PlainDate(year: 2026, month: 3, day: 20)
        for (k, h) in [-0.833, -7.165, -18].enumerated() { assertClose(StarNightfall.eveningSunAt(date, 31.778, 35.235, h), m["evening"][k].d, 1e-3, "haze moment ms", "evening \(h)") }
        for (k, h) in [-0.833, -16.1].enumerated() { assertClose(StarNightfall.morningSunAt(date, 31.778, 35.235, h), m["morning"][k].d, 1e-3, "haze moment ms", "morning \(h)") }
        let sky = StarNightfall.starsAt(1774026000000, 31.778, 35.235, StarNightfall.Options(aod: 0.2))
        for (k, e) in m["starsAt"].array.enumerated() {
            assertClose(sky[k].alt, e["alt"].d, 1e-9, "sky star", "alt \(k)"); assertClose(sky[k].az, e["az"].d, 1e-9, "sky star", "az \(k)")
            assertClose(sky[k].mag, e["mag"].d, 0, "sky star", "mag \(k)"); assertClose(sky[k].limit, e["limit"].d, 1e-9, "sky star", "limit \(k)")
        }
        let haze = try fx["haze"].decode(HazeData.self)
        for s in fx["seriesAt"].array { assertClose(StarNightfall.hazeSeriesAt(haze.forecast!, s["ms"].d), s["v"].d, 1e-12, "haze aod", "seriesAt") }
        for c in fx["hazeOn"].array {
            var h = haze
            if c["gefs"].b { h.forecastSource = "gefs"; h.aodScale = 20 }
            let mo = HazeMoment(depressionDeg: c["moment"]["depressionDeg"].d, rising: c["moment"]["rising"].b)
            let r = StarNightfall.hazeOn(h, PlainDate(string: c["date"].s)!, mo)
            let what = "\(c["date"].s) \(mo)"
            guard let r = r else { XCTAssertTrue(c["result"].isNull, what); continue }
            assertClose(r.aod, c["result"]["aod"].d, 1e-9, "haze aod", what)
            assertClose(r.aodRef, c["result"]["aodRef"].d, 1e-9, "haze aod", what)
            XCTAssertEqual(r.forecast, c["result"]["forecast"].b, what)
        }
    }
}
