import XCTest
import KosherSwift
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// ROYZmanimCalendar against the website's ZemanFunctions (Fixtures/generate/calendar/generate-calendar.mjs): the same
/// recorded data loaded by the Swift loader (replay, frozen clock), the same settings (base level on, the maintainers'
/// elevation rule), every website getter, and every zman the iOS app shows through the KosherSwift getter it calls.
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
        let melakha: [MelakhaTzet]
        let m = c["melakha"]
        if case .array? = m.v { melakha = m.array.map { MelakhaTzet(minutes: $0["minutes"].dOpt, degree: $0["degree"].dOpt) } }
        else { melakha = [MelakhaTzet(minutes: m["minutes"].dOpt, degree: m["degree"].dOpt)] }
        let data = v["data"].b
        return ROYZmanimSettings(elevationChoice: ElevationChoice(rawValue: v["elevationChoice"].s)!, inIsrael: v["inIsrael"].b,
                                 fixedMil: c["fixedMil"].b, rtKulah: c["rtKulah"].b, candleLighting: c["candleLighting"].d,
                                 melakha: melakha, hazeTzet: c["hazeTzet"].b, hazeMaxDelayMinutes: c["hazeMaxDelayMinutes"].dOpt,
                                 humidity: c["humidity"].b, seaSurfaceLayer: c["seaSurfaceLayer"].b,
                                 weather: data, terrain: data, haze: data)
    }

    /// The place's data as the app would load it: the Swift loader over the recordings at the website run's clock.
    static func load(_ place: RefractionFixtures.Place, options: RefractionLoader.Options) async throws -> (RefractionData, Replay) {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent(place.slug))
        ReplayURLProtocol.replay = replay
        let clock = TestClock(place.clock)
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()),
                                  userAgent: "ROYZmanimKit-tests", now: { clock.now }, sleep: { _ in })
        let loader = RefractionLoader(environment: env, cache: MemoryRefractionCache(), status: RefractionStatus())
        return (await loader.load(place.lat, place.lon, options: options), replay)
    }

    // ── the getters ──

    typealias Getter = (ROYZmanimCalendar) -> Date?

    /// The website's getters, by the name the generator wrote them under.
    static let website: [(String, Getter)] = [
        ("getAlotHashahar", { $0.getAlotHashahar() }), ("getMisheyakir", { $0.getMisheyakir() }),
        ("getEarlyMisheyakir", { $0.getEarlyMisheyakir() }), ("getNetz", { $0.getNetz()?.time }),
        ("getSofZemanShemaMGA", { $0.getSofZemanShemaMGA() }), ("getSofZemanShemaGRA", { $0.getSofZemanShemaGRA() }),
        ("getSofZemanBerakhothShema", { $0.getSofZemanBerakhothShema() }), ("getSofZemanAhilathHametz", { $0.getSofZemanAhilathHametz() }),
        ("getSofZemanBiurHametz", { $0.getSofZemanBiurHametz() }), ("getHatzoth", { $0.getHatzoth() }),
        ("getMinhaGedolah", { $0.getMinhaGedolah() }), ("getMinhaGedolahIkar", { $0.getMinhaGedolahIkar() }),
        ("getMinchaKetana", { $0.getMinchaKetana() }), ("getPlagHaminhaHalachaBrurah", { $0.getPlagHaminhaHalachaBrurah() }),
        ("getPlagHaminhaYalkutYosef", { $0.getPlagHaminhaYalkutYosef() }), ("getPlagHaminhaMaamarMordechi", { $0.getPlagHaminhaMaamarMordechi() }),
        ("getCandleLighting", { $0.getCandleLighting() }), ("getShkiya", { $0.getShkiya() }),
        ("getElevatedSunrise", { $0.getElevatedSunrise() }), ("getTzet", { $0.getTzet() }), ("getTzetHumra", { $0.getTzetHumra() }),
        ("getTzetMelakha", { $0.getTzetMelakha()?.time }), ("getTzetRT", { $0.getTzetRT() }), ("getSolarMidnight", { $0.getSolarMidnight() }),
        ("testSunriseHBWorking", { $0.testSunriseHBWorking() }), ("getAsiTzet", { $0.getAsiTzet() }),
        ("getSofZemanSeuda", { $0.getSofZemanSeuda() }), ("getSofZemanMelakha", { $0.getSofZemanMelakha() }),
        ("customDawn", { $0.customDawn() }),
        ("getTzetMelakhaFlyer", { $0.getTzetMelakha(flyer)?.time }),
        ("getTzetMelakhaLenient", { $0.getTzetMelakha(flyer, multiHandle: .lenient)?.time }),
        ("getTzetMelakhaStringent", { $0.getTzetMelakha(flyer, multiHandle: .stringent)?.time }),
    ]
    static let flyer = [MelakhaTzet(minutes: 27, degree: 6.75), MelakhaTzet(minutes: 30, degree: 7.165)]

    /// What the iOS app shows (ZmanimFactory), each through the KosherSwift getter it calls on the calendar once the app
    /// glue is in (see the table in ROYZmanimProvider.swift), against the website getter it corresponds to.
    /// (label, Ohr HaChaim getter, Amudeh Hora'ah getter, website key, only when elevation is on)
    static let app: [(String, Getter?, Getter?, String, Bool)] = [
        ("Alot Hashachar", { $0.getAlos72Zmanis() }, { $0.getAlosAmudeiHoraah() }, "getAlotHashahar", false),
        ("Talit and Tefilin (60)", { $0.getMisheyakir60MinutesZmanis() }, { $0.getMisheyakir60AmudeiHoraah() }, "getMisheyakir", false),
        ("Talit and Tefilin (66)", { $0.getMisheyakir66MinutesZmanis() }, { $0.getMisheyakir66AmudeiHoraah() }, "getEarlyMisheyakir", false),
        ("HaNetz (elevated)", { $0.getSunrise() }, { $0.getSunrise() }, "getElevatedSunrise", true),
        ("HaNetz", { $0.getNetz()?.time }, { $0.getNetz()?.time }, "getNetz", false),
        ("Sof Zman Shma MGA", { $0.getSofZmanShmaMGA72MinutesZmanis() }, { $0.getSofZmanShmaMGA72MinutesZmanisAmudeiHoraah() }, "getSofZemanShemaMGA", false),
        ("Sof Zman Shma GRA", { $0.getSofZmanShmaGRA() }, { $0.getSofZmanShmaGRA() }, "getSofZemanShemaGRA", false),
        ("Brachot Shma", { $0.getSofZmanTfilaGRA() }, { $0.getSofZmanTfilaGRA() }, "getSofZemanBerakhothShema", false),
        ("Achilat Chametz", { $0.getSofZmanTfilaMGA72MinutesZmanis() }, { $0.getSofZmanAchilatChametzAmudeiHoraah() }, "getSofZemanAhilathHametz", false),
        ("Biur Chametz", { $0.getSofZmanBiurChametzMGA72MinutesZmanis() }, { $0.getSofZmanBiurChametzMGAAmudeiHoraah() }, "getSofZemanBiurHametz", false),
        ("Chatzot", { $0.getChatzosHayom() }, { $0.getChatzosHayom() }, "getHatzoth", false),
        ("Mincha Gedolah", { $0.getMinchaGedolaGRAGreaterThan30() }, { $0.getMinchaGedolaGRAGreaterThan30() }, "getMinhaGedolah", false),
        ("Mincha Ketana", { $0.getMinchaKetanaGRA() }, { $0.getMinchaKetanaGRA() }, "getMinchaKetana", false),
        ("Plag HaMincha (HB)", { $0.getPlagHaminchaGRA() }, { $0.getPlagHaminchaGRA() }, "getPlagHaminhaHalachaBrurah", false),
        ("Plag HaMincha (YY)", { $0.getPlagHaminchaYalkutYosef() }, { $0.getPlagHaminchaYalkutYosefAmudeiHoraah() }, "getPlagHaminhaYalkutYosef", false),
        ("Candle Lighting", { $0.getCandleLighting() }, { $0.getCandleLighting() }, "getCandleLighting", false),
        ("Sunset", { $0.getShkiya() }, { $0.getShkiya() }, "getShkiya", false),
        ("Tzeit Hacochavim", { $0.getTzais13Point5MinutesZmanis() }, { $0.getTzaisAmudeiHoraah() }, "getTzet", false),
        ("Tzeit L'Chumra / Fast Ends", nil, { $0.getTzaisAmudeiHoraahLChumra() }, "getTzetHumra", false),
        ("Shabbat / Chag Ends", { $0.getTzaisAteretTorah() }, { $0.getTzaisShabbosAmudeiHoraah() }, "getTzetMelakha", false),
        ("Rabbeinu Tam", { $0.getTzais72Zmanis() }, { $0.getTzais72ZmanisAmudeiHoraahLkulah() }, "getTzetRT", false),
        ("Chatzot Layla", { $0.getChatzosHalayla() }, { $0.getChatzosHalayla() }, "getSolarMidnight", false),
    ]

    /// The app's own helpers (Extensions.swift, statically dispatched, so the calendar cannot override them), copied: what
    /// the app shows today where it doesn't call a KosherSwift getter. Not asserted: their deviation is reported.
    static let appHelpers: [(String, (ROYZmanimCalendar, Bool) -> Date?, String)] = [
        ("app getChatzot (half day)", { c, _ in c.getChatzos(begin: c.getSunriseBasedOnElevationSetting(), end: c.getSunsetBasedOnElevationSetting()) ?? c.getSunTransit() }, "getHatzoth"),
        ("app getSolarMidnightIfSunTransitNil", { c, _ in AppMirror.solarMidnightIfSunTransitNil(c) }, "getSolarMidnight"),
        ("app getSunsetBasedOnElevationSetting as Sunset", { c, _ in c.getSunsetBasedOnElevationSetting() }, "getShkiya"),
        ("app getTzeit20MinutesZmanit (Ohr HaChaim L'Chumra)", { c, ah in ah ? nil : c.getShaahZmanisGRA().flatMap { c.getSunsetBasedOnElevationSetting()?.addingTimeInterval($0 / 3) } }, "getTzetHumra"),
        ("app getTzeitShabbatAmudeiHoraah (no haze)", { c, ah in ah ? AppMirror.tzeitShabbatAmudeiHoraah(c) : nil }, "getTzetMelakha"),
        ("app getMinchaGedolaGreaterThan30", { c, _ in AppMirror.minchaGedolaGreaterThan30(c) }, "getMinhaGedolah"),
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
        let (data, replay) = try await Self.load(place, options: RefractionLoader.Options())
        XCTAssertEqual(replay.unknown, [], "\(place.slug): URLs not in the recordings")
        let (none, noneReplay) = try await Self.load(place, options: RefractionLoader.Options(weather: false, terrain: false, haze: false))
        XCTAssertNil(none.provider); XCTAssertNil(none.horizon); XCTAssertNil(none.haze)
        XCTAssertEqual(noneReplay.asked, [], "\(place.slug): the three switches off fetch nothing")

        let web = Stats(), ios = Stats(), helpers = Stats()
        var loaded: ROYZmanimContext?    // the variants on the same data share the ray traces (with(settings:))
        var erevPesach = 0
        for v in g["variants"].array {
            let name = v["name"].s
            let settings = Self.settings(v)
            let context: ROYZmanimContext
            if !v["data"].b { context = ROYZmanimContext(settings: settings, data: none) }
            else if let l = loaded { context = l.with(settings: settings) }
            else { context = ROYZmanimContext(settings: settings, data: data); loaded = context }
            let tag = "\(place.slug) \(name)"
            XCTAssertEqual(context.baseLevelAvailable, v["data"].b && v["baseAvailable"].b, "\(tag): base level available")
            XCTAssertEqual(context.resolvedUseElevation, v["config"]["elevation"].b, "\(tag): resolved elevation")
            let cal = ROYZmanimCalendar(geoLocation: geo, context: context)
            let ah = !settings.fixedMil
            for (dayString, day) in (v["days"].v?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
                cal.localDate = PlainDate(string: dayString)!.localDate
                let gd = J(day)
                let what = "\(tag) \(dayString)"
                func compare(_ stats: Stats, _ key: String, _ got: Date?, _ wantJ: J, _ label: String, assert: Bool = true) {
                    guard let want = wantJ.dOpt else {
                        if assert { XCTAssertNil(got, "\(what) \(label): website has none") }
                        return
                    }
                    guard let got = got else { XCTFail("\(what) \(label): nil, website \(want)"); return }
                    let dev = abs(got.timeIntervalSince1970 * 1000 - want)
                    stats.note(key, dev, what)
                    if assert { XCTAssertLessThanOrEqual(dev, Self.toleranceMs, "\(what) \(label)") }
                }
                for (key, getter) in Self.website { compare(web, key, getter(cal), gd[key], key) }
                XCTAssertEqual(cal.getNetz()?.isVisible, gd["netzIsVisual"].b, "\(what) netz visible")
                // the day's state
                let r = gd["range"]
                compare(web, "range.hoursSunrise", cal.getSunriseBasedOnElevationSetting(), r["hoursSunrise"], "hours sunrise")
                compare(web, "range.hoursSunset", cal.getSunsetBasedOnElevationSetting(), r["hoursSunset"], "hours sunset")
                compare(web, "range.seaLevelSunrise", cal.getSeaLevelSunrise(), r["seaLevelSunrise"], "sea-level sunrise")
                compare(web, "range.tzethakokhavim", ah ? cal.getTzais72ZmanisAmudeiHoraah() : cal.getTzais72Zmanis(),
                        r["tzethakokhavim"], "Tzet HaKokhavim (RT seasonal)")
                if r["base"].isNull { XCTAssertNil(cal.baseLevelDayInfo, "\(what): base level") }
                else if let b = cal.baseLevelDayInfo {
                    XCTAssertEqual(b.sunriseBaseM, r["base"]["sunrise"].d, accuracy: 1e-6, "\(what) base sunrise")
                    XCTAssertEqual(b.sunsetBaseM, r["base"]["sunset"].d, accuracy: 1e-6, "\(what) base sunset")
                    XCTAssertEqual(b.hoursFrom.rawValue, r["base"]["hoursFrom"].s, "\(what) hours from")
                } else { XCTFail("\(what): no base level, website has one") }
                if let h = gd["hazeDelayMs"].dOpt { XCTAssertEqual(cal.getHazeDelayMs() ?? .nan, h, "\(what) haze delay") }
                else { XCTAssertNil(cal.getHazeDelayMs(), "\(what) haze delay") }
                XCTAssertEqual(cal.getHazeDelayStatus()?.rawValue, gd["hazeDelayStatus"].sOpt, "\(what) haze status")
                let tm = cal.getTzetMelakha()
                if let info = gd["tzetMelakhaInfo"].v, case .object = info {
                    XCTAssertEqual(tm?.minutes, J(info)["minutes"].dOpt, "\(what) Tzet Melakha minutes")
                    XCTAssertEqual(tm?.degree, J(info)["degree"].dOpt, "\(what) Tzet Melakha degree")
                    XCTAssertEqual(tm?.hazeDelayMs, J(info)["hazeDelayMs"].dOpt, "\(what) Tzet Melakha haze delay")
                }
                // what the app shows
                cal.ateretTorahSunsetOffset = settings.melakha.first?.minutes ?? 40
                for (label, ohr, amudei, key, needsElevation) in Self.app {
                    if needsElevation && !cal.resolvedUseElevation { continue }
                    guard let getter = ah ? amudei : ohr else { continue }
                    let t = getter(cal)
                    // KosherSwift gives the chametz times on Erev Pesach only (as the app shows them)
                    if label.hasSuffix("Chametz") && t == nil && dayString != "2027-04-21" { continue }
                    if label.hasSuffix("Chametz") && dayString == "2027-04-21" { erevPesach += 1 }
                    compare(ios, label, t, gd[key], label)
                }
                for (label, helper, key) in Self.appHelpers {
                    if let t = helper(cal, ah) { compare(helpers, label, t, gd[key], label, assert: false) }
                }
            }
        }
        XCTAssertGreaterThan(erevPesach, 0, "\(place.slug): the chametz times were compared")
        print(web.report("\(place.slug) website getters"))
        print(ios.report("\(place.slug) iOS getters"))
        print(helpers.report("\(place.slug) app helpers left as they are (not asserted)"))
        Deviations.shared.note("calendar website getters ms", web.overall, place.slug)
        Deviations.shared.note("calendar iOS getters ms", ios.overall, place.slug)
    }

    func testJerusalem() async throws { try await runPlace("jerusalem") }
    func testBneiBrak() async throws { try await runPlace("bnei-brak") }
    func testDeadSea() async throws { try await runPlace("dead-sea") }
    func testLakewood() async throws { try await runPlace("lakewood") }
    func testLondon() async throws { try await runPlace("london") }
    func testMoscow() async throws { try await runPlace("moscow") }
}

/// Copies of the app's Extensions.swift helpers (they are statically dispatched extension methods in the app target).
enum AppMirror {
    static func solarMidnightIfSunTransitNil(_ c: ComprehensiveZmanimCalendar) -> Date? {
        let sunTransit = c.getSunTransit(startOfDay: c.getSunrise(), endOfDay: c.getSunset())
        c.workingDate = c.workingDate.addingTimeInterval(86400)
        let sunTransitTomorrow = c.getSunTransit(startOfDay: c.getSunrise(), endOfDay: c.getSunset())
        c.workingDate = c.workingDate.addingTimeInterval(-86400)
        guard let a = sunTransit, let b = sunTransitTomorrow else { return c.getSolarMidnight() }
        return AstronomicalCalendar.getTimeOffset(time: a, offset: (b.timeIntervalSince1970 - a.timeIntervalSince1970) / 2)
    }

    static func degreeTzet(_ c: ComprehensiveZmanimCalendar, _ degree: Double) -> Date? {
        let tzait = c.getSunsetOffsetByDegrees(offsetZenith: AstronomicalCalendar.GEOMETRIC_ZENITH + degree)
        let midnight = c.getSolarMidnight()
        guard let t = tzait, midnight == nil || t <= midnight! else { return degree > 5.2 ? degreeTzet(c, 5.2) : midnight }
        return t
    }

    static func tzeitShabbatAmudeiHoraah(_ c: ComprehensiveZmanimCalendar) -> Date? {
        let tzait = degreeTzet(c, 7.165)
        if let t = tzait, let twenty = c.getTzaisAteretTorah(minutes: 20) {
            if twenty > t { return twenty }
            if let m = c.getSolarMidnight(), m < t { return m }
        }
        return tzait
    }

    static func minchaGedolaGreaterThan30(_ c: ComprehensiveZmanimCalendar) -> Date? {
        let chatzot = c.getChatzos(begin: c.getSunriseBasedOnElevationSetting(), end: c.getSunsetBasedOnElevationSetting()) ?? c.getSunTransit()
        let thirty = AstronomicalCalendar.getTimeOffset(time: chatzot, offset: 30 * 60)
        guard let mg = c.getMinchaGedolaGRA(), let thirty else { return thirty }
        return thirty > mg ? thirty : mg
    }
}
