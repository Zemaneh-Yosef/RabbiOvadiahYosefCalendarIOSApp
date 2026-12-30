import XCTest
import KosherSwift
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// The app-facing façade: loading through it gives the website's times, the stored data serves a later launch without
/// network (widgets, notifications), and the elevation rule (an explicit "off" wins, also in Israel).
final class ProviderTests: XCTestCase {
    func jerusalem() throws -> (RefractionFixtures.Place, J, GeoLocation) {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("jerusalem") })
        let g = try CalendarParityTests.golden(place.slug)
        let geo = GeoLocation(locationName: g["name"].s, latitude: g["lat"].d, longitude: g["lon"].d, elevation: g["elevation"].d,
                              timeZone: TimeZone(identifier: g["tz"].s)!)
        return (place, g, geo)
    }

    func provider(_ place: RefractionFixtures.Place, cache: RefractionCache) throws -> (ROYZmanimProvider, Replay) {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent(place.slug))
        ReplayURLProtocol.replay = replay
        let clock = TestClock(place.clock)
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()),
                                  userAgent: "ROYZmanimKit-tests", now: { clock.now }, sleep: { _ in })
        return (ROYZmanimProvider(cache: cache, environment: env, status: RefractionStatus()), replay)
    }

    func variant(_ g: J, _ name: String) -> J { g["variants"].array.first { $0["name"].s == name }! }

    func testLoadThenCachedWithoutNetwork() async throws {
        let (place, g, geo) = try jerusalem()
        let cache = MemoryRefractionCache()
        let (p, replay) = try provider(place, cache: cache)
        let v = variant(g, "ohr")
        let settings = CalendarParityTests.settings(v)
        let day = v["days"]["2026-12-30"]
        let date = PlainDate(string: "2026-12-30")!.localDate

        let cal = await p.calendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay.unknown, [])
        XCTAssertTrue(cal.baseLevelAvailable)
        XCTAssertTrue(cal.resolvedUseElevation)
        XCTAssertNotNil(p.nextRefresh(for: geo, settings: settings))
        XCTAssertEqual((cal.getHaNetz() ?? cal.getHaNetzFallback())!.timeIntervalSince1970 * 1000, day["getNetz"].d, accuracy: 1)
        XCTAssertEqual(cal.getListedSunset()!.timeIntervalSince1970 * 1000, day["getShkiya"].d, accuracy: 1)
        // a second call while current: no requests
        replay.reset()
        _ = await p.calendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay.asked, [])

        // a later launch (a widget): only what was stored, no network at all
        let (later, replay2) = try provider(place, cache: cache)
        let cached = later.cachedCalendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay2.asked, [])
        XCTAssertTrue(later.baseLevelAvailable(for: geo, settings: settings))
        XCTAssertEqual((cached.getHaNetz() ?? cached.getHaNetzFallback())!.timeIntervalSince1970 * 1000, day["getNetz"].d, accuracy: 1)
        XCTAssertEqual(cached.getListedSunset()!.timeIntervalSince1970 * 1000, day["getShkiya"].d, accuracy: 1)
        XCTAssertEqual((cached.getHazeDelay(degree: 7.165) ?? .nan) * 1000, day["hazeDelayMs"].d, accuracy: 1)

        // nothing stored, nothing loaded: standard air, as the website without data
        let (fresh, replay3) = try provider(place, cache: MemoryRefractionCache())
        let bare = fresh.cachedCalendar(for: geo, date: PlainDate(string: "2027-03-20")!.localDate, settings: settings)
        XCTAssertEqual(replay3.asked, [])
        XCTAssertFalse(bare.baseLevelAvailable)
        let nodata = variant(g, "nodata-ohr")["days"]["2027-03-20"]
        XCTAssertEqual(bare.getListedSunset()!.timeIntervalSince1970 * 1000, nodata["getShkiya"].d, accuracy: 1)
        XCTAssertEqual(bare.getAlos72Zmanis()!.timeIntervalSince1970 * 1000, nodata["getAlotHashahar"].d, accuracy: 1)
    }

    /// A first visit: the forecast days' visible sunrise from the first part of the horizon, the later days' when the rest is in, and
    /// the same time for the days both have.
    func testFirstVisitShowsTheNextDaysThenTheRest() async throws {
        let (place, g, geo) = try jerusalem()
        let (p, replay) = try provider(place, cache: MemoryRefractionCache())
        let v = variant(g, "ohr"), settings = CalendarParityTests.settings(v)
        let near = PlainDate(string: "2026-12-30")!.localDate, far = PlainDate(string: "2027-03-20")!.localDate
        let complete = expectation(forNotification: ROYZmanimProvider.horizonDidComplete, object: nil)
        let quick = await p.context(for: geo, settings: settings, quick: true)
        XCTAssertNotNil(quick.horizon?.window)
        let first = ROYZmanimCalendar(geoLocation: geo, context: quick, localDate: near)
        let netz = try XCTUnwrap(first.getHaNetz())
        XCTAssertEqual(netz.timeIntervalSince1970 * 1000, v["days"]["2026-12-30"]["getNetz"].d, accuracy: 1)
        first.localDate = far
        XCTAssertNil(first.getHaNetz())
        await fulfillment(of: [complete], timeout: 30)
        let cal = p.cachedCalendar(for: geo, date: far, settings: settings)
        XCTAssertNil(cal.context.horizon?.window)
        XCTAssertEqual(try XCTUnwrap(cal.getHaNetz()).timeIntervalSince1970 * 1000, v["days"]["2027-03-20"]["getNetz"].d, accuracy: 1)
        cal.localDate = near
        XCTAssertTrue(cal.hasVisibleSunrise, "worked out already, from the part")
        XCTAssertEqual(cal.getHaNetz(), netz)
        XCTAssertEqual(replay.unknown, [])
    }

    /// The user's explicit "off" wins in Israel, even where the place has a base level: sea-level times.
    func testExplicitOffInIsraelIsSeaLevel() async throws {
        let (place, g, geo) = try jerusalem()
        let (p, replay) = try provider(place, cache: MemoryRefractionCache())
        let off = ROYZmanimSettings(elevationChoice: .userOff, inIsrael: true)
        let cal = await p.calendar(for: geo, date: PlainDate(string: "2027-01-01")!.localDate, settings: off)
        let askedBefore = replay.asked.count
        XCTAssertTrue(cal.baseLevelAvailable)
        XCTAssertFalse(cal.resolvedUseElevation)
        XCTAssertNil(cal.baseLevelDayInfo)
        XCTAssertEqual(cal.getSunsetBasedOnElevationSetting(), cal.getSeaLevelSunset())
        XCTAssertEqual(cal.getListedSunset(), cal.getSeaLevelSunset())
        let web = variant(g, "ohr-off")["days"]["2027-01-01"]
        XCTAssertEqual(cal.getListedSunset()!.timeIntervalSince1970 * 1000, web["getShkiya"].d, accuracy: 1)
        XCTAssertEqual(cal.getTzais13Point5MinutesZmanis()!.timeIntervalSince1970 * 1000, web["getTzet"].d, accuracy: 1)

        // unset in Israel with a base level: elevation on, the base level used; explicitly on: the same
        let unset = ROYZmanimSettings(elevationChoice: .unset, inIsrael: true)
        let on = ROYZmanimSettings(elevationChoice: .userOn, inIsrael: true)
        for s in [unset, on] {
            let c = await p.calendar(for: geo, date: PlainDate(string: "2027-01-01")!.localDate, settings: s)
            XCTAssertTrue(c.resolvedUseElevation)
            XCTAssertNotNil(c.baseLevelDayInfo)
        }
        // the switch loads nothing again, and the visible sunrise is the same either way
        XCTAssertEqual(replay.asked.filter { !$0.contains("/v1/base?") }.count, askedBefore)
        let onCal = p.cachedCalendar(for: geo, date: PlainDate(string: "2027-01-01")!.localDate, settings: on)
        XCTAssertNotNil(cal.getHaNetz())
        XCTAssertTrue(onCal.hasVisibleSunrise)
        XCTAssertEqual(onCal.getHaNetz(), cal.getHaNetz())
        // unset: on while the refraction server can be reached, also outside Israel (Android 66a82ca); when it can't, on in
        // Israel only; a choice the user made wins either way
        let abroad = ROYZmanimContext.standard(ROYZmanimSettings(elevationChoice: .unset, inIsrael: false))
        let home = ROYZmanimContext.standard(ROYZmanimSettings(elevationChoice: .unset, inIsrael: true))
        let chosenOn = ROYZmanimContext.standard(ROYZmanimSettings(elevationChoice: .userOn, inIsrael: false))
        XCTAssertTrue(abroad.resolvedUseElevation)
        ServerReachability.report(false)
        defer { ServerReachability.report(true) }
        XCTAssertFalse(abroad.resolvedUseElevation)
        XCTAssertTrue(home.resolvedUseElevation)
        XCTAssertTrue(chosenOn.resolvedUseElevation)
        XCTAssertFalse(ElevationChoice.userOff.resolved(serverReachable: true, inIsrael: true))
    }

    /// Places the same data serve have one context, and those left behind don't stay in memory.
    func testPlacesLeftBehindAreLetGo() async throws {
        let (place, _, geo) = try jerusalem()
        let (p, replay) = try provider(place, cache: MemoryRefractionCache())
        let settings = ROYZmanimSettings(inIsrael: true)
        func at(_ dLat: Double) -> GeoLocation {
            GeoLocation(locationName: "", latitude: geo.getLatitude() + dLat, longitude: geo.getLongitude(), elevation: 0, timeZone: geo.getTimeZone())
        }
        weak var first = await p.context(for: geo, settings: settings)
        XCTAssertNotNil(first)
        let asked = replay.asked.count
        XCTAssertTrue(p.cachedContext(for: at(0.0001), settings: settings) === first)
        // other cities, none of them stored
        for i in 1...3 { _ = p.cachedContext(for: at(Double(i)), settings: settings) }
        XCTAssertNil(first)
        XCTAssertFalse(p.isInMemory(geo, settings: settings))
        // back again: from storage; a memory warning leaves what is in use
        let again = p.cachedContext(for: geo, settings: settings)
        XCTAssertNotNil(again.horizon)
        XCTAssertEqual(replay.asked.count, asked)
        p.clearMemory()
        XCTAssertTrue(p.cachedContext(for: geo, settings: settings) === again)
    }

    /// A copy keeps the data (the app builds its list from copies): the same visible sunrise and offsets.
    func testCopyKeepsTheData() async throws {
        let (place, _, geo) = try jerusalem()
        let (p, _) = try provider(place, cache: MemoryRefractionCache())
        let cal = await p.calendar(for: geo, date: PlainDate(string: "2026-12-30")!.localDate, settings: ROYZmanimSettings(inIsrael: true))
        cal.candleLightingOffset = 40
        let copy = cal.copy()
        XCTAssertTrue(copy.context === cal.context)
        XCTAssertEqual(copy.candleLightingOffset, 40)
        XCTAssertEqual(copy.resolvedUseElevation, cal.resolvedUseElevation)
        XCTAssertNotNil(cal.getHaNetz())
        XCTAssertEqual(copy.getHaNetz(), cal.getHaNetz())
        XCTAssertEqual(copy.getListedSunset(), cal.getListedSunset())
    }

    /// A visible sunrise computed once is stored: a later launch (a new context from the same stored data) finds it without
    /// ray tracing; other data (another forecast) don't.
    func testVisibleSunriseIsStored() async throws {
        let (place, _, geo) = try jerusalem()
        let cache = MemoryRefractionCache()
        let (p, _) = try provider(place, cache: cache)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir); VisibleSunriseStore.shared = nil }
        VisibleSunriseStore.shared = VisibleSunriseStore(directory: dir, now: { place.clock })
        let date = PlainDate(string: "2026-12-30")!.localDate
        let settings = ROYZmanimSettings(inIsrael: true)
        let cal = await p.calendar(for: geo, date: date, settings: settings)
        XCTAssertFalse(cal.hasVisibleSunrise)
        let netz = try XCTUnwrap(cal.getHaNetz())

        // a later launch: a new store reading the file, a new context from what is stored
        try await Task.sleep(nanoseconds: 1_500_000_000) // the write is deferred
        VisibleSunriseStore.shared = VisibleSunriseStore(directory: dir, now: { place.clock })
        let (later, _) = try provider(place, cache: cache)
        let again = later.cachedCalendar(for: geo, date: date, settings: settings)
        XCTAssertTrue(again.hasVisibleSunrise)
        XCTAssertEqual(again.getHaNetz(), netz)

        // other weather data: not used
        let other = ROYZmanimContext(settings: settings, atmosphereProvider: again.context.atmosphereProvider, horizon: again.context.horizon,
                                     weatherStamp: "123|true")
        XCTAssertFalse(ROYZmanimCalendar(geoLocation: geo, context: other, localDate: date).hasVisibleSunrise)
    }

    /// Newer data (another forecast): on the main thread the time stored from the older data stands in until the new one is traced.
    @MainActor
    func testOlderVisibleSunriseStandsInWhileTraced() async throws {
        let (place, _, geo) = try jerusalem()
        let (p, _) = try provider(place, cache: MemoryRefractionCache())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vs-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: dir)
            VisibleSunriseStore.shared = nil
            ROYZmanimContext.defersMainThreadTraces = false
        }
        let store = VisibleSunriseStore(directory: dir, now: { place.clock })
        VisibleSunriseStore.shared = store
        let date = PlainDate(string: "2026-12-30")!.localDate
        let settings = ROYZmanimSettings(inIsrael: true)
        let cal = await p.calendar(for: geo, date: date, settings: settings)
        let netz = try XCTUnwrap(cal.getHaNetz())
        let key = "\(geo.getLatitude())|\(geo.getLongitude())|\(geo.getTimeZone().identifier)|2026-12-30"
        XCTAssertNotNil(store.getOlder(key))
        store.put(key, fingerprint: "older", ms: netz.timeIntervalSince1970 * 1000 - 7000) // what an older forecast gave

        ROYZmanimContext.defersMainThreadTraces = true
        let newer = ROYZmanimContext(settings: settings, atmosphereProvider: cal.context.atmosphereProvider, horizon: cal.context.horizon,
                                     weatherStamp: "123|true")
        let shown = ROYZmanimCalendar(geoLocation: geo, context: newer, localDate: date)
        let done = expectation(forNotification: ROYZmanimContext.deferredTracesDidFinish, object: nil)
        XCTAssertEqual(try XCTUnwrap(shown.getHaNetz()).timeIntervalSince(netz), -7, accuracy: 0.002)
        await fulfillment(of: [done], timeout: 30)
        XCTAssertTrue(shown.hasVisibleSunrise)
        XCTAssertEqual(shown.getHaNetz(), netz)
    }

    /// A visible sunrise another thread is tracing is waited for, not traced again.
    func testVisibleSunriseIsTracedOnceWhenAskedTwice() {
        let context = ROYZmanimContext.standard(ROYZmanimSettings(inIsrael: false))
        let made = NSLock()
        var count = 0
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let ms = context.visibleSunrise("40.8|-73.7|23.0|America/New_York|2026-12-09") {
                made.lock(); count += 1; made.unlock()
                Thread.sleep(forTimeInterval: 0.2)
                return 1_765_282_000_000
            }
            XCTAssertEqual(ms, 1_765_282_000_000)
        }
        XCTAssertEqual(count, 1)
    }
}
