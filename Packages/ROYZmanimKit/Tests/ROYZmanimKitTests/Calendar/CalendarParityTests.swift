import XCTest
import KosherSwift
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// ROYZmanimCalendar against the website's ZemanFunctions (Fixtures/generate/calendar/generate-calendar.mjs), with the
/// same recorded data loaded by the Swift loader (replay, frozen clock) and the same settings (base level on, the elevation
/// rule): the base level, the sunrise and sunset pairs, the visible sunrise and its fallback, the full disk, candle
/// lighting, the haze delay, and the GRA seasonal zmanim KosherSwift counts from the hours' pair. The app's other zmanim
/// follow the Android app, not the website, and are not compared.
final class CalendarParityTests: XCTestCase {
    /// Allowed difference (ms). The goal is 0; Date's double seconds carry ~0.1 microsecond.
    static let toleranceMs = 1000.0

    struct Variant {
        let name: String
        let settings: ROYZmanimSettings
        let data: Bool
        let golden: J
    }

    static func golden(_ slug: String) throws -> J {
        J(try JSONValue.parse(Data(contentsOf: RefractionFixtures.golden.appendingPathComponent("calendar/\(slug).json"))))
    }

    static func settings(_ v: J) -> ROYZmanimSettings {
        let c = v["config"]
        let data = v["data"].b
        return ROYZmanimSettings(elevationChoice: ElevationChoice(rawValue: v["elevationChoice"].s)!, inIsrael: v["inIsrael"].b,
                                 weather: data, terrain: data, haze: data && c["hazeTzet"].b,
                                 hazeMaxDelayMinutes: c["hazeMaxDelayMinutes"].dOpt, humidity: c["humidity"].b,
                                 seaSurfaceLayer: c["seaSurfaceLayer"].b)
    }

    /// The place's data as the app would load it: the Swift loader over the recordings at the website run's clock.
    static func load(_ place: RefractionFixtures.Place, options: RefractionLoader.Options) async throws -> (RefractionData, Replay, OwnBases) {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent(place.slug))
        ReplayURLProtocol.replay = replay
        let clock = TestClock(place.clock)
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()),
                                  userAgent: "ROYZmanimKit-tests", now: { clock.now }, sleep: { _ in })
        let loader = RefractionLoader(environment: env, cache: MemoryRefractionCache(), status: RefractionStatus())
        return (await loader.load(place.lat, place.lon, options: options), replay, loader.ownBases)
    }

    /// As the website's run asked: the whole horizon and the place's own base level.
    static func whole(_ place: RefractionFixtures.Place) -> RefractionLoader.Options {
        var o = RefractionLoader.Options()
        o.heightM = place.elevation
        return o
    }

    // ── the getters ──

    typealias Getter = (ROYZmanimCalendar) -> Date?

    /// (label, getter, website key, only when elevation is on)
    static let compared: [(String, Getter, String, Bool)] = [
        ("hours sunrise", { $0.getSunriseBasedOnElevationSetting() }, "range.hoursSunrise", false),
        ("hours sunset", { $0.getSunsetBasedOnElevationSetting() }, "range.hoursSunset", false),
        ("sea-level sunrise", { $0.getSeaLevelSunrise() }, "range.seaLevelSunrise", false),
        ("listed sunset", { $0.getListedSunset() }, "getShkiya", false),
        ("elevated sunrise", { $0.getSunrise() }, "getElevatedSunrise", true),
        ("HaNetz", { $0.getHaNetz() ?? $0.getHaNetzFallback() }, "getNetz", false),
        ("full disk", { $0.getSunriseFullDisk() }, "testSunriseHBWorking", false),
        ("candle lighting", { $0.getCandleLighting() }, "getCandleLighting", false),
        ("Sof Zman Shma GRA", { $0.getSofZmanShmaGRA() }, "getSofZemanShemaGRA", false),
        ("Brachot Shma", { $0.getSofZmanTfilaGRA() }, "getSofZemanBerakhothShema", false),
        ("Mincha Ketana", { $0.getMinchaKetanaGRA() }, "getMinchaKetana", false),
        ("Plag HaMincha (HB)", { $0.getPlagHaminchaGRA() }, "getPlagHaminhaHalachaBrurah", false),
    ]

    // ── the run ──

    final class Stats {
        var max: [String: (Double, String)] = [:]
        var compared = 0
        func note(_ key: String, _ dev: Double, _ what: String) {
            compared += 1
            if dev > (max[key]?.0 ?? -1) { max[key] = (dev, what) }
        }
        var overall: Double { max.values.map { $0.0 }.max() ?? 0 }
        func report(_ title: String) -> String {
            "\(title): \(compared) compared, max \(overall) ms\n" + max.keys.sorted().map { "    \($0): \(max[$0]!.0) ms (\(max[$0]!.1))" }.joined(separator: "\n")
        }
    }

    func runPlace(_ slugPrefix: String) async throws {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix(slugPrefix) })
        let g = try Self.golden(place.slug)
        let geo = GeoLocation(locationName: g["name"].s, latitude: g["lat"].d, longitude: g["lon"].d, elevation: g["elevation"].d,
                              timeZone: TimeZone(identifier: g["tz"].s)!)
        let (data, replay, bases) = try await Self.load(place, options: Self.whole(place))
        XCTAssertEqual(replay.unknown, [], "\(place.slug): URLs not in the recordings")
        let (none, noneReplay, _) = try await Self.load(place, options: RefractionLoader.Options(weather: false, terrain: false, haze: false))
        XCTAssertNil(none.provider); XCTAssertNil(none.horizon); XCTAssertNil(none.haze)
        XCTAssertEqual(noneReplay.asked, [], "\(place.slug): the three switches off fetch nothing")

        let stats = Stats()
        var loaded: ROYZmanimContext?    // the variants on the same data share the ray traces (with(settings:))
        for v in g["variants"].array {
            let name = v["name"].s
            let settings = Self.settings(v)
            let context: ROYZmanimContext
            if !v["data"].b { context = ROYZmanimContext(settings: settings, data: none) }
            else if let l = loaded { context = l.with(settings: settings) }
            else { context = ROYZmanimContext(settings: settings, data: data, ownBases: bases); loaded = context }
            let tag = "\(place.slug) \(name)"
            // a variant without data is the refraction server not reached: the elevation default is then on in Israel only
            // (Android 66a82ca), as the website's rule gives without a base level
            ServerReachability.report(v["data"].b)
            defer { ServerReachability.report(true) }
            XCTAssertEqual(context.baseLevelAvailable, v["data"].b && v["baseAvailable"].b, "\(tag): base level available")
            XCTAssertEqual(context.resolvedUseElevation, v["config"]["elevation"].b, "\(tag): resolved elevation")
            let cal = ROYZmanimCalendar(geoLocation: geo, context: context)
            cal.candleLightingOffset = v["config"]["candleLighting"].d
            for (dayString, day) in (v["days"].v?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
                cal.localDate = PlainDate(string: dayString)!.localDate
                let gd = J(day)
                let what = "\(tag) \(dayString)"
                for (label, getter, key, needsElevation) in Self.compared {
                    if needsElevation && !cal.resolvedUseElevation { continue }
                    let want = key.hasPrefix("range.") ? gd["range"][String(key.dropFirst(6))] : gd[key]
                    guard let w = want.dOpt else { XCTAssertNil(getter(cal), "\(what) \(label): website has none"); continue }
                    guard let got = getter(cal) else { XCTFail("\(what) \(label): nil, website \(w)"); continue }
                    let dev = abs(got.timeIntervalSince1970 * 1000 - w)
                    stats.note(label, dev, what)
                    XCTAssertLessThanOrEqual(dev, Self.toleranceMs, "\(what) \(label)")
                }
                XCTAssertEqual(cal.getHaNetz() != nil, gd["netzIsVisual"].b, "\(what) netz visible")
                let r = gd["range"]
                if r["base"].isNull { XCTAssertNil(cal.baseLevelDayInfo, "\(what): base level") }
                else if let b = cal.baseLevelDayInfo {
                    XCTAssertEqual(b.sunriseBaseM, r["base"]["sunrise"].d, accuracy: 1e-6, "\(what) base sunrise")
                    XCTAssertEqual(b.sunsetBaseM, r["base"]["sunset"].d, accuracy: 1e-6, "\(what) base sunset")
                    XCTAssertEqual(b.hoursFrom.rawValue, r["base"]["hoursFrom"].s, "\(what) hours from")
                } else { XCTFail("\(what): no base level, website has one") }
                let degree = v["config"]["melakha"]["degree"].dOpt ?? 7.165
                if let h = gd["hazeDelayMs"].dOpt {
                    XCTAssertEqual((cal.getHazeDelay(degree: degree) ?? .nan) * 1000, h, accuracy: 1, "\(what) haze delay")
                } else {
                    XCTAssertNil(cal.getHazeDelay(degree: degree), "\(what) haze delay")
                }
            }
        }
        print(stats.report("\(place.slug)"))
        Deviations.shared.note("calendar ms", stats.overall, place.slug)
    }

    func testJerusalem() async throws { try await runPlace("jerusalem") }
    func testBneiBrak() async throws { try await runPlace("bnei-brak") }
    func testDeadSea() async throws { try await runPlace("dead-sea") }
    func testLakewood() async throws { try await runPlace("lakewood") }
    func testLondon() async throws { try await runPlace("london") }
    func testMoscow() async throws { try await runPlace("moscow") }
}
