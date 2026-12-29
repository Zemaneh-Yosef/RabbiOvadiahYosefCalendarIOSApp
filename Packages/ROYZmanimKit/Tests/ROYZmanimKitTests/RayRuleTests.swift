import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// Rays a duct holds, the three-second rule of the visible sunrise, its fallback to average air, and vantage points left out, against the
/// website's solver (Fixtures/generate/generate-rays.mjs). The rules are in CALCULATION-INVARIANTS.md.
final class RayRuleTests: XCTestCase {
    static let fx = Fixtures.json("astro-rays.json")
    var fx: J { Self.fx }
    let date = TestAir.date("2026-12-27")
    /// 0.01 ms of sunrise: the Sun climbs at most 15" a second
    let agreesDeg = 1e-5 * 15 / 3600

    /// The website's duct-air.mjs: warmer by `rise` C from 25 to 200 m than at 2 m, the same all along the path.
    static func duct(_ rise: Double, _ distancesKm: [Double] = [0, 10, 25, 50, 100, 200, 400]) -> [PathProfile] {
        let hs: [Double] = [2, 25, 50, 100, 200, 500, 1000, 3000, 9000]
        let ts = [4, 4 + rise, 4 + rise, 4 + rise, 4 + rise, 6, 3, -9, -47]
        var p = 1013.25
        let levels: [ProfileLevel] = hs.indices.map { i in
            if i > 0 { p *= exp(-9.80665 * (hs[i] - hs[i - 1]) / (287.053 * (273.15 + (ts[i - 1] + ts[i]) / 2))) }
            return ProfileLevel(h: hs[i], t: ts[i], p: p)
        }
        return distancesKm.map { PathProfile(distanceKm: $0, levels: levels) }
    }
    static func medium(_ path: [PathProfile]) -> PathMedium { PathMedium(path, surfaceLayer: false, latitudeDeg: 45) }
    func place(_ eyeM: Double) -> GeoLocation {
        GeoLocation(locationName: "made up", latitude: 45, longitude: 12, elevation: eyeM, timeZone: TimeZone(identifier: "Europe/Rome")!)
    }
    func flat(_ deg: Double, from: Double = 105) -> [HorizonPoint] { (0..<9).map { .observed(azimuthDeg: from + 5 * Double($0), elevationDeg: deg) } }
    func provider(_ rise: Double, monthly: Bool = false) -> AtmosphereProvider {
        let spec = AtmosphereSpec.path(Self.duct(rise), key: "duct\(rise)")
        let forecast = ClosureAtmosphereProvider { _, _, _ in spec }
        guard monthly else { return forecast }
        return ChainedAtmosphereProvider(forecast, MonthlyClimateProvider(ClimateNormals(minC: fx["averages"]["minC"].doubles, meanC: fx["averages"]["meanC"].doubles)))
    }
    func calculator(_ provider: AtmosphereProvider?) -> ROYSPACalculator {
        let c = ROYSPACalculator()
        c.configureForLocation(place(0))
        c.setAtmosphereProvider(provider)
        return c
    }

    // MARK: Rays

    func testRays() throws {
        let R = fx["earthM"].d
        for c in fx["rays"].array {
            let m = Self.medium(try c["path"].decode([PathProfile].self))
            for r in c["rays"].array {
                assertClose(m.refraction(r["eye"].d, r["deg"].d, R, 0), r["refraction"].d, 1e-6, "held ray deg", "\(c["air"].s) \(r["eye"].d) m \(r["deg"].d) deg")
            }
        }
        for a in fx["along"].array { assertClose(Self.medium(Self.duct(3)).heightAt(2, 0, R, a["km"].d * 1000, 0, nil)!, a["height"].d, 1e-6, "along level m", "\(a["km"].d) km") }
    }

    func testAnEyeAHairFromTheLevelIsHeldInFewSteps() {
        let work = RayWork(mostSteps: 600_000)
        RayWork.$current.withValue(work) {
            for rise in [3.0, 5] { for off in [1e-14, 1e-12, 1e-10, 1e-8, 1e-6, 1e-4] { for side in [1.0, -1] {
                XCTAssertTrue(Self.medium(Self.duct(rise)).refraction(2 + side * off, 0, fx["earthM"].d, 0).isNaN, "\(side * off) m, \(rise) C")
            } } }
        }
        XCTAssertFalse(work.ranOut)
    }

    /// The same air with one more, equal column farther than the ray goes never comes to the lookup: each ray is traced to the end.
    func testTheSkyLookupGivesWhatTracingGives() {
        let hs: [Double] = [2, 110, 320, 760, 1500, 3000], ts: [Double] = [4, 9, 8, 6, 2, -8]
        for humidity in [false, true] {
            let levels = zip(hs, ts).map { ProfileLevel(h: $0, t: $1, p: 1016 * exp(-$0 / 8200), rh: 60) }
            func air(_ kms: [Double]) -> PathMedium { PathMedium(kms.map { PathProfile(distanceKm: $0, levels: levels) }, surfaceLayer: false, humidity: humidity) }
            let looked = air([0, 50, 150]), traced = air([0, 50, 150, 5000]), here = air([0]), hereTraced = air([0, 5000])
            var compared = 0
            for eye in [2.0, 40, 800, 3500] {
                var a = -0.2
                while a < 12 {
                    let got = looked.refraction(eye, a, 6371000, 0), want = traced.refraction(eye, a, 6371000, 0)
                    assertClose(got, want, agreesDeg, "sky lookup deg", "\(eye) m, \(a) deg")
                    if want.isFinite { compared += 1 }
                    a += a < 2 ? 0.07 : 0.9
                }
            }
            XCTAssertGreaterThan(compared, 100)
            for eye in [2.0, 2999.999, 3500] { for i in 0..<100 {
                let a = 89 + Double(i) / 100
                assertClose(here.refraction(eye, a, 6371000, 0), hereTraced.refraction(eye, a, 6371000, 0), agreesDeg, "sky lookup deg", "\(eye) m, \(a) deg")
            } }
        }
    }

    func testABoundingRayStaysWithinItsSlack() {
        let R = fx["earthM"].d
        for rise in [-0.2, 0.5, 1, 1.5] {
            let m = Self.medium(Self.duct(rise))
            for ho in [2.0, 30, 120, 900] { for i in 0...12 {
                let a = (1 - Double(i) / 10) * -(2 * ho / R).squareRoot() * 180 / Double.pi
                assertClose(m.boundRefraction(ho, a, R, -ho / 2), m.refraction(ho, a, R, -ho / 2), 0.01 / 5, "bounding ray deg", "\(rise) C, \(ho) m, \(a) deg")
            } }
        }
    }

    // MARK: Failures

    func testRunningOutOfStepsFailsTheSunriseAndNothingIsKept() throws {
        let c = calculator(provider(1)), whole = try c.visibleSunrise(date, place(1.8), flat(0.2))
        let fresh = calculator(provider(1))
        fresh.mostRaySteps = 5
        XCTAssertThrowsError(try fresh.visibleSunrise(date, place(1.8), flat(0.2))) { XCTAssertTrue($0 is RayWorkError) }
        XCTAssertTrue(fresh.getVisibleSunrise(date, place(1.8), flat(0.2)).isNaN)
        XCTAssertTrue(fresh.getVisibleSunset(date, place(1.8), flat(0.2, from: 215)).isNaN)
        fresh.mostRaySteps = RAY_MOST_STEPS
        XCTAssertEqual(try fresh.visibleSunrise(date, place(1.8), flat(0.2)), whole)
    }

    func testAVantagePointThatRanOutFailsThePlaceOnAnyCores() {
        for cores in [1, 4] {
            let c = calculator(provider(1))
            c.parallelism = cores
            c.mostRaySteps = 5
            XCTAssertThrowsError(try c.visibleSunrise(date, place(1.8), set(1.8, [0.2, 0.2, 0.2, 0.2, 0.2])))
            XCTAssertTrue(c.getVisibleEvents(date, place(1.8), set(1.8, [0.2, 0.2]), .sunrise).isEmpty)
        }
    }

    func testTheListedSunriseFallsBackToTheStandardHorizon() {
        let c = calculator(provider(1)), plain = calculator(nil)
        c.mostRaySteps = 5
        XCTAssertEqual(c.getSunrises(date, place(0)).seaLevel, plain.getSunrises(date, place(0)).seaLevel)
    }

    func testAFailedSunriseIsTriedOnceMoreAndNotStored() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let before = VisibleSunriseStore.shared
        VisibleSunriseStore.shared = VisibleSunriseStore(directory: dir)
        defer { VisibleSunriseStore.shared = before; try? FileManager.default.removeItem(at: dir) }
        let context = ROYZmanimContext.standard(ROYZmanimSettings(inIsrael: true)), key = "test|2099-01-01"
        var tries = 0
        XCTAssertTrue(context.visibleSunrise(key) { tries += 1; throw RayWorkError() }.isNaN)
        XCTAssertEqual(tries, 2)
        XCTAssertNil(VisibleSunriseStore.shared!.get(key, fingerprint: context.fingerprint!))
        // the same run of the app doesn't try over and over; the next does, and "not seen" is an answer
        XCTAssertTrue(context.visibleSunrise(key) { tries += 1; return 5 }.isNaN)
        XCTAssertEqual(tries, 2)
        let next = ROYZmanimContext.standard(ROYZmanimSettings(inIsrael: true))
        XCTAssertTrue(next.visibleSunrise(key) { tries += 1; if tries == 3 { throw RayWorkError() }; return Double.nan }.isNaN)
        XCTAssertEqual(tries, 4)
        XCTAssertEqual(VisibleSunriseStore.shared!.get(key, fingerprint: next.fingerprint!)?.isNaN, true)
    }

    // MARK: The visible sunrise

    func testSunrisesOverAPlainHorizon() {
        for c in fx["plain"].array {
            let o = c["options"], eye = c["eye"].d, geo = place(eye), horizon = flat(c["angle"].d)
            var options = VisibleOptions(inversionCorrection: o["inversionCorrection"].bOpt, limb: o["limb"].sOpt, observerHeightM: o["observerHeightM"].dOpt,
                                         eyeAboveGroundM: o["eyeAboveGroundM"].dOpt)
            let calc = calculator(provider(c["rise"].d, monthly: c["monthly"].b)), what = "\(c["rise"].d) C, \(c["angle"].d) deg, \(eye) m, \(c["options"].v.map { "\($0)" } ?? "")"
            let listed = calc.getSunrises(date, geo).seaLevel
            assertClose(calc.getVisibleSunrise(date, geo, horizon, options), c["sunrise"].d, 1000, "rule sunrise ms", what)
            XCTAssertEqual(calc.getSunrises(date, geo).seaLevel, listed, "the forecast is back after it")
            assertClose(calc.getVisibleSunset(date, geo, flat(c["angle"].d, from: 215), options), c["sunset"].d, 1000, "duct sunset ms", what)
            options.averageIfHeld = false
            assertClose(calc.getVisibleSunrise(date, geo, horizon, options), c["sharp"].d, 1000, "sharp sunrise ms", what)
            let average = calculator(provider(0, monthly: true).monthly.flatMap { c["monthly"].b ? $0 : nil })
            assertClose(average.getVisibleSunrise(date, geo, horizon, options), c["average"].d, 1000, "average sunrise ms", what)
        }
    }

    func set(_ height: Double, _ elevations: [Double]) -> HorizonSet {
        var s = HorizonSet(mode: "vantage", points: elevations.enumerated().map { i, e in
            HorizonSetPoint(lat: 45 + Double(i) / 1000, lon: 12, ground: 0, height: height,
                            sunrise: (0..<200).map { .observed(azimuthDeg: 100 + Double($0) / 5, elevationDeg: e) }, sunset: [])
        })
        s.fullHorizons = true
        return s
    }

    func testSunrisesOverAPlace() {
        for c in fx["sets"].array {
            for cores in [1, 4] {
                let calc = calculator(provider(c["rise"].d, monthly: true))
                calc.parallelism = cores
                assertClose(calc.getVisibleSunrise(date, place(1.8), set(c["height"].d, c["elevations"].doubles), VisibleOptions(inversionCorrection: true)),
                            c["sunrise"].d, 1000, "rule sunrise ms", "place of \(c["height"].d) m, \(c["elevations"].doubles), \(c["rise"].d) C")
            }
        }
    }

    func testASunNotSeenForAnotherReasonStaysNotSeen() {
        let c = calculator(provider(1, monthly: true))
        XCTAssertTrue(c.getVisibleSunrise(date, place(1.8), flat(0.5, from: 280), VisibleOptions(maxGapDeg: 5)).isNaN)
    }

    func testVantagePointsLeftOutChangeNoTime() throws {
        let points = try fx["points"].decode([HorizonSetPoint].self)
        var set = HorizonSet(mode: "vantage", points: points)
        set.fullHorizons = true
        let geo = GeoLocation(locationName: "test", latitude: 40.8, longitude: -73.7, elevation: 0, timeZone: TimeZone(identifier: "America/New_York")!)
        for c in fx["vantage"].array {
            let path = try c["air"].s == "standard" ? nil : fx["airs"][c["air"].s].decode([PathProfile].self)
            func calculator(skip: Bool) -> ROYSPACalculator {
                let calc = ROYSPACalculator()
                calc.configureForLocation(geo)
                if let path { let spec = AtmosphereSpec.path(path, key: c["air"].s); calc.setAtmosphereProvider(ClosureAtmosphereProvider { _, _, _ in spec }) }
                calc.skipSpots = skip
                return calc
            }
            let d = TestAir.date(c["day"].s), what = "\(c["air"].s) \(c["day"].s) \(c["limb"].s)"
            var options = VisibleOptions(inversionCorrection: true, limb: c["limb"].s)
            let calc = calculator(skip: true)
            assertClose(calc.getVisibleSunrise(d, geo, set, options), c["sunrise"].d, 1000, "rule sunrise ms", what)
            assertClose(calc.getVisibleSunset(d, geo, set, options), c["sunset"].d, 1000, "duct sunset ms", what)
            options.averageIfHeld = false
            let sharp = calc.getVisibleSunrise(d, geo, set, options)
            assertClose(sharp, c["sharp"].d, 1000, "sharp sunrise ms", what)
            XCTAssertEqual(sharp, calculator(skip: false).getVisibleSunrise(d, geo, set, options), what)
        }
    }

    func testNoPointHasALongerNightThanTheOneUsedForThePlace() {
        let c = ROYSPACalculator()
        func at(_ lat: Double, _ lon: Double) -> GeoLocation { GeoLocation(locationName: "", latitude: lat, longitude: lon, elevation: 30, timeZone: TimeZone(identifier: "UTC")!) }
        for lat in [-52, 0, 31.8, 40.6, 60, 66] {
            for k in 0..<16 {
                let day = TestAir.date("2026-09-05").plusDays(24 * k)
                let geos = [(0, 0), (0.12, 0.2), (-0.1, -0.2), (0.05, 0.3), (-0.02, -0.3)].map { at(lat + $0.0, 12 + $0.1) }
                let most = c.longestNight(day, geos)
                for g in geos { XCTAssertFalse(c.nightHours(day, g) > most, "\(lat) \(day)") }
            }
        }
    }

    // MARK: The rule itself

    func testTheRuleAsksForWhatTheWebsitesDoes() throws {
        for c in fx["rule"].array {
            let path = try c["path"].decode([PathProfile].self), script = c["script"].array, what = "\(c["name"].s) eye \(c["eye"].d), \(c["angle"].d) deg"
            var n = 0
            let answer = SunriseRule.time(AtmosphereSpec.path(path, key: "k"), high: c["high"].b) { request in
                let asked = c["asked"][n], ms = script[min(n, script.count - 1)].dOpt
                n += 1
                var reading = SunriseRule.Reading(ms: ms ?? .nan, held: ms == nil, eye: c["eye"].d, angle: c["angle"].d)
                switch request {
                case .forecast: XCTAssertEqual(asked.sOpt, "forecast", what)
                case .average:
                    XCTAssertEqual(asked.sOpt, "average", what)
                    reading.ms = 5000; reading.held = false
                case .version(let spec):
                    XCTAssertEqual(spec.key, asked["key"].s, what)
                    let columns = spec.path!.map { $0.levels }
                    if asked["columns"].isNull { XCTAssertEqual(columns.map { Double($0.count) }, asked["counts"].doubles, what); break }
                    XCTAssertEqual(columns.map { $0.count }, asked["columns"].array.map { $0.array.count }, what)
                    for (levels, want) in zip(columns, asked["columns"].array) {
                        for (l, w) in zip(levels, want.array) {
                            assertClose(l.h, w["h"].d, 1e-9, "rule level", what); assertClose(l.t, w["t"].d, 1e-9, "rule level", what)
                            assertClose(l.p, w["p"].d, 1e-9, "rule level", what); assertClose(l.rh ?? .nan, w["rh"].d, 1e-9, "rule level", what)
                        }
                    }
                }
                return reading
            }
            XCTAssertEqual(n, c["asked"].array.count, what)
            assertClose(answer, c["answer"].d, 1e-6, "rule answer ms", what)
        }
        for h in fx["heights"].array { assertClose(SunriseRule.low(h["eye"].d, h["angle"].d), h["low"].d, 1e-9, "rule height m", "\(h["eye"].d)") }
        for w in fx["weights"].array { assertClose(SunriseRule.weight(w["m"].d), w["weight"].d, 1e-12, "rule weight", "\(w["m"].d)") }
    }

    /// The same fixture's air is the tests' own made-up air.
    func testTheMadeUpAirIsTheWebsites() throws {
        let c = fx["rays"].array.first { $0["air"].s == "duct 3" }!
        let theirs = try c["path"].decode([PathProfile].self), ours = Self.duct(3)
        for (a, b) in zip(theirs, ours) { for (x, y) in zip(a.levels, b.levels) { XCTAssertEqual(x.t, y.t); XCTAssertEqual(x.p, y.p, accuracy: 1e-9) } }
    }
}
