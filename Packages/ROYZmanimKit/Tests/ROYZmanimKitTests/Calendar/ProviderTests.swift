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
        let day = v["days"]["2026-12-03"]
        let date = PlainDate(string: "2026-12-03")!.localDate

        let cal = await p.calendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay.unknown, [])
        XCTAssertTrue(cal.baseLevelAvailable)
        XCTAssertTrue(cal.resolvedUseElevation)
        XCTAssertNotNil(p.nextRefresh(for: geo, settings: settings))
        XCTAssertEqual(cal.getNetz()!.time.timeIntervalSince1970 * 1000, day["getNetz"].d, accuracy: 1)
        XCTAssertEqual(cal.getShkiya()!.timeIntervalSince1970 * 1000, day["getShkiya"].d, accuracy: 1)
        // a second call while current: no requests
        replay.reset()
        _ = await p.calendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay.asked, [])

        // a later launch (a widget): only what was stored, no network at all
        let (later, replay2) = try provider(place, cache: cache)
        let cached = later.cachedCalendar(for: geo, date: date, settings: settings)
        XCTAssertEqual(replay2.asked, [])
        XCTAssertTrue(later.baseLevelAvailable(for: geo, settings: settings))
        XCTAssertEqual(cached.getNetz()!.time.timeIntervalSince1970 * 1000, day["getNetz"].d, accuracy: 1)
        XCTAssertEqual(cached.getShkiya()!.timeIntervalSince1970 * 1000, day["getShkiya"].d, accuracy: 1)
        XCTAssertEqual(cached.getTzetMelakha()!.time.timeIntervalSince1970 * 1000, day["getTzetMelakha"].d, accuracy: 1)

        // nothing stored, nothing loaded: standard air, as the website without data
        let (fresh, replay3) = try provider(place, cache: MemoryRefractionCache())
        let bare = fresh.cachedCalendar(for: geo, date: PlainDate(string: "2027-03-20")!.localDate, settings: settings)
        XCTAssertEqual(replay3.asked, [])
        XCTAssertFalse(bare.baseLevelAvailable)
        let nodata = variant(g, "nodata-ohr")["days"]["2027-03-20"]
        XCTAssertEqual(bare.getShkiya()!.timeIntervalSince1970 * 1000, nodata["getShkiya"].d, accuracy: 1)
        XCTAssertEqual(bare.getAlotHashahar()!.timeIntervalSince1970 * 1000, nodata["getAlotHashahar"].d, accuracy: 1)
    }

    /// The user's explicit "off" wins in Israel, even where the place has a base level: sea-level times.
    func testExplicitOffInIsraelIsSeaLevel() async throws {
        let (place, g, geo) = try jerusalem()
        let (p, _) = try provider(place, cache: MemoryRefractionCache())
        let off = ROYZmanimSettings.app(amudeiHoraah: false, inIsrael: true, useElevation: false, shabbatOffset: 30)
        let cal = await p.calendar(for: geo, date: PlainDate(string: "2026-12-05")!.localDate, settings: off)
        XCTAssertTrue(cal.baseLevelAvailable)
        XCTAssertFalse(cal.resolvedUseElevation)
        XCTAssertNil(cal.baseLevelDayInfo)
        XCTAssertEqual(cal.getSunsetBasedOnElevationSetting(), cal.getSeaLevelSunset())
        XCTAssertEqual(cal.getShkiya(), cal.getSeaLevelSunset())
        let web = variant(g, "ohr-off")["days"]["2026-12-05"]
        XCTAssertEqual(cal.getShkiya()!.timeIntervalSince1970 * 1000, web["getShkiya"].d, accuracy: 1)
        XCTAssertEqual(cal.getTzais13Point5MinutesZmanis()!.timeIntervalSince1970 * 1000, web["getTzet"].d, accuracy: 1)

        // unset in Israel with a base level: elevation on, the base level used; explicitly on: the same
        let unset = ROYZmanimSettings.app(amudeiHoraah: false, inIsrael: true, useElevation: nil, shabbatOffset: 30)
        let on = ROYZmanimSettings.app(amudeiHoraah: false, inIsrael: true, useElevation: true, shabbatOffset: 30)
        for s in [unset, on] {
            let c = await p.calendar(for: geo, date: PlainDate(string: "2026-12-05")!.localDate, settings: s)
            XCTAssertTrue(c.resolvedUseElevation)
            XCTAssertNotNil(c.baseLevelDayInfo)
        }
        // no data outside Israel, unset: off
        let abroad = ROYZmanimContext.standard(ROYZmanimSettings.app(amudeiHoraah: true, inIsrael: false, useElevation: nil, shabbatOffset: 40))
        XCTAssertFalse(abroad.resolvedUseElevation)
    }
}
