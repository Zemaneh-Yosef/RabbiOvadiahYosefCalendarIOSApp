import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// Visible sunrise / sunset over horizon sets and plain profiles (items 7-9, 15), thresholds and the refraction view.
final class VisibleTests: XCTestCase {
    let fx = Fixtures.json("astro-visible.json")
    lazy var sets: [String: HorizonSet] = [
        "point": Fixtures.horizon("horizon-jerusalem-point.json"),
        "vantage": Fixtures.horizon("horizon-jerusalem-vantage.json"),
        "coast": Fixtures.horizon("horizon-telaviv-coast.json"),
    ]
    lazy var places: [String: J] = {
        let r = Fixtures.json("astro-riseset.json")
        var m = Dictionary(uniqueKeysWithValues: r["places"].array.map { ($0["name"].s, $0) })
        m["Tel Aviv"] = fx["tlv"]
        return m
    }()

    func options(_ o: J) -> VisibleOptions {
        VisibleOptions(limbPoints: o["limbPoints"].dOpt.map { Int($0) }, stepSeconds: o["stepSeconds"].dOpt, maxGapDeg: o["maxGapDeg"].dOpt,
                       inversionCorrection: o["inversionCorrection"].bOpt, limb: o["limb"].sOpt, observerHeightM: o["observerHeightM"].dOpt)
    }

    func testHorizonSets() {
        for c in fx["cases"].array {
            let geo = TestAir.geo(places[c["place"].s]!)
            let calc = TestAir.calc(geo, c["air"].s, c["settings"])
            let set = sets[c["set"].s]!
            let d = TestAir.date(c["date"].s)
            let o = options(c["options"])
            let what = "\(c["set"].s) \(c["air"].s) \(c["date"].s) \(c["options"].v.map { "\($0)" } ?? "") \(c["settings"].v.map { "\($0)" } ?? "")"
            assertClose(calc.getVisibleSunrise(d, geo, set, o), c["sunrise"].d, 1000, "visible ms", "\(what) sunrise")
            assertClose(calc.getVisibleSunset(d, geo, set, o), c["sunset"].d, 1000, "visible ms", "\(what) sunset")
        }
    }

    func testPlainProfiles() throws {
        let deadSea = try fx["deadSeaProfile"].decode([HorizonPoint].self)
        let observed = try fx["observedProfile"].decode([HorizonPoint].self)
        for c in fx["plain"].array {
            let isDead = c["profile"].s == "deadsea"
            let geo = TestAir.geo(places[isDead ? "Dead Sea" : "Jerusalem"]!)
            let calc = TestAir.calc(geo, c["air"].s)
            let d = TestAir.date(c["date"].s)
            let o = options(c["options"])
            let profile = isDead ? deadSea : observed
            let what = "\(c["profile"].s) \(c["air"].s) \(c["date"].s)"
            assertClose(calc.getVisibleSunrise(d, geo, profile, o), c["sunrise"].d, 1000, "visible ms", "\(what) sunrise")
            assertClose(calc.getVisibleSunset(d, geo, profile, o), c["sunset"].d, 1000, "visible ms", "\(what) sunset")
            if !c["thresholds"].isNull {
                let ev: SolarEvent = isDead ? .sunrise : .sunset
                let th = calc.getHorizonThresholds(d, geo, profile, ev, ObserverHeight(heightM: o.observerHeightM))
                compare(th, c["thresholds"], what)
            }
        }
    }

    func compare(_ th: HorizonThresholds, _ e: J, _ what: String) {
        XCTAssertEqual(th.azimuthDeg.count, e["azimuthDeg"].array.count, what)
        for k in 0..<min(th.azimuthDeg.count, e["azimuthDeg"].array.count) {
            assertClose(th.azimuthDeg[k], e["azimuthDeg"][k].d, 1e-9, "threshold deg", "\(what) az \(k)")
            assertClose(th.apparentDeg[k], e["apparentDeg"][k].d, 1e-6, "threshold deg", "\(what) app \(k)")
            assertClose(th.thresholdDeg[k], e["thresholdDeg"][k].d, 1e-6, "threshold deg", "\(what) thr \(k)")
        }
    }

    func testVisibleEventsAndRefractionView() {
        let geo = TestAir.geo(places["Jerusalem"]!)
        let calc = TestAir.calc(geo, "standard")
        let events = calc.getVisibleEvents(TestAir.date("2026-03-20"), geo, sets["vantage"]!, .sunrise)
        let expected = fx["events"].array
        XCTAssertEqual(events.count, expected.count)
        for (k, e) in zip(events, expected).enumerated() {
            assertClose(e.0.epochMs, e.1["epochMs"].d, 1000, "visible ms", "event \(k)")
            XCTAssertEqual(e.0.lat, e.1["lat"].d); XCTAssertEqual(e.0.lon, e.1["lon"].d); XCTAssertEqual(e.0.height, e.1["height"].d)
        }
        let point = sets["point"]!.points[0]
        for v in fx["view"].array {
            let c = TestAir.calc(geo, v["air"].s)
            let d = TestAir.date("2026-03-20")
            let r = c.getRefractionFor(d, geo, .sunrise)
            for (k, t) in [-1.0, -0.5, 0, 0.3, 2, 7].enumerated() { assertClose(r.apparentOf(t), v["apparentOf"][k].d, 1e-6, "refraction view deg", "\(v["air"].s) app \(t)") }
            for (k, a) in [-0.6, -0.2, 0, 0.5, 3, 8].enumerated() { assertClose(r.trueOf(a), v["trueOf"][k].d, 1e-6, "refraction view deg", "\(v["air"].s) true \(a)") }
            for (k, (h, dm)) in [(900.0, 15000.0), (700, 2000), (1100, 60000)].enumerated() {
                assertClose(r.elevationOf(h, dm), v["elevationOf"][k].d, 1e-6, "refraction view deg", "\(v["air"].s) elev \(k)")
            }
            let th = c.getHorizonThresholds(d, geo, point.sunrise!, .sunrise, ObserverHeight(heightM: point.height, groundM: point.ground))
            compare(th, v["thresholds"], "view \(v["air"].s)")
        }
    }

    /// The rays of a visible sunrise are shared out among the cores, each with its own copy of the air: the thresholds, and so
    /// the times, are exactly those of one core.
    func testThresholdsAreTheSameOnAnyNumberOfCores() {
        let geo = TestAir.geo(places["Jerusalem"]!)
        let d = TestAir.date("2026-03-20")
        var traced = 0
        for air in ["inversion", "warmPath", "standard"] {
            for setName in ["vantage", "coast"] {
                for p in sets[setName]!.points {
                    guard let profile = p.horizon(.sunrise), profile.count >= 2 else { continue }
                    let spot = GeoLocation(locationName: "", latitude: p.lat, longitude: p.lon, elevation: max(0, p.height), timeZone: geo.getTimeZone())
                    let observer = ObserverHeight(heightM: p.height, groundM: p.ground)
                    let one = TestAir.calc(geo, air); one.parallelism = 1
                    let many = TestAir.calc(geo, air); many.parallelism = 6
                    let a = one.getHorizonThresholds(d, spot, profile, .sunrise, observer)
                    let b = many.getHorizonThresholds(d, spot, profile, .sunrise, observer)
                    let what = "\(air) \(setName) \(p.lat),\(p.lon)"
                    XCTAssertEqual(a.azimuthDeg, b.azimuthDeg, what)
                    XCTAssertEqual(a.apparentDeg, b.apparentDeg, what)
                    XCTAssertEqual(a.thresholdDeg, b.thresholdDeg, what)
                    traced += 1
                }
            }
        }
        XCTAssertGreaterThan(traced, 3)
        let c1 = TestAir.calc(geo, "inversion"); c1.parallelism = 1
        let c6 = TestAir.calc(geo, "inversion"); c6.parallelism = 6
        let events1 = c1.getVisibleEvents(d, geo, sets["vantage"]!, .sunrise)
        let events6 = c6.getVisibleEvents(d, geo, sets["vantage"]!, .sunrise)
        XCTAssertEqual(events1.map { $0.epochMs }, events6.map { $0.epochMs })
    }

    /// A path air's copies (for the other cores) answer exactly as it does, and keep its key.
    func testPathAirSiblingsAnswerTheSame() throws {
        let p = Fixtures.json("astro-primitives.json")["paths"].array.first { $0["name"].s == "inversion" }!
        let m = PathMedium(try p["profiles"].decode([PathProfile].self))
        XCTAssertTrue(m.sibling(0) === m)
        let s = m.sibling(2)!
        XCTAssertTrue(m.sibling(2)! === s)
        XCTAssertFalse(s === m)
        XCTAssertEqual(s.key, m.key)
        for fl in [0.0, 50, 300] { XCTAssertEqual(m.seaHorizon(800, 6371008.8, fl), s.seaHorizon(800, 6371008.8, fl)) }
        XCTAssertEqual(m.refraction(800, 0.2, 6371008.8, 0), s.refraction(800, 0.2, 6371008.8, 0))
        XCTAssertNil(SphericalMedium(Atmosphere(temperatureC: 15, pressureMb: 1013.25, heightM: 0, vapourMb: 0, latitudeDeg: .nan)).sibling(1))
    }

    /// The refraction view's ridgeOf reduces a server point exactly as the thresholds do (the horizon view's ridge).
    func testRidgeOfMatchesThresholds() {
        let geo = TestAir.geo(places["Jerusalem"]!)
        let d = TestAir.date("2026-03-20")
        for set in ["point", "vantage"] {
            for p in sets[set]!.points {
                for ev in [SolarEvent.sunrise, .sunset] {
                    guard let profile = p.horizon(ev), profile.count >= 2 else { continue }
                    let c = TestAir.calc(geo, "standard")
                    let spot = GeoLocation(locationName: "", latitude: p.lat, longitude: p.lon, elevation: max(0, p.height), timeZone: geo.getTimeZone())
                    let observer = ObserverHeight(heightM: p.height, groundM: p.ground)
                    let view = c.getRefractionFor(d, spot, ev, observer)
                    let th = c.getHorizonThresholds(d, spot, profile, ev, observer)
                    let ordered = profile.enumerated().sorted {
                        let a = ($0.element.azimuthDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                        let b = ($1.element.azimuthDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                        return a != b ? a < b : $0.offset < $1.offset
                    }
                    XCTAssertEqual(ordered.count, th.apparentDeg.count)
                    for (k, e) in ordered.enumerated() where e.element.isDem {
                        assertClose(view.ridgeOf(e.element), th.apparentDeg[k], 1e-9, "ridge deg", "\(set) \(ev) az \(e.element.azimuthDeg)")
                    }
                }
            }
        }
        XCTAssertFalse(TestAir.calc(geo, "standard").getRefractionFor(d, geo, .sunrise).provided)
    }
}
