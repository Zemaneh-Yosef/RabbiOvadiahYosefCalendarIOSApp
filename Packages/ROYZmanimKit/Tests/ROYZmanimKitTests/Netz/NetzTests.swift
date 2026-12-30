import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The Netz countdown screen's non-UI parts: against the website's own code (Fixtures/netz.json, generate-netz.mjs) where
/// it has them (the Sun's size, the refraction the Sun is drawn with, the vantage spot, the tile maths), else against the
/// geometry they draw (the panorama's ridge at the standard-air elevation angle) and the Android app's rules.
final class NetzTests: XCTestCase {
    static let fixture = Fixtures.json("netz.json")

    // MARK: Website parity

    func testSunRadiusMatchesWebsite() {
        XCTAssertEqual(SkyColors.sunRadiusDeg, Self.fixture["sunRadius"].d)
    }

    func testRefractionAndElevationMatchWebsite() {
        for r in Self.fixture["refraction"].array {
            XCTAssertEqual(SkyColors.refractionTrue(r["alt"].d), r["true"].d, accuracy: 1e-13)
            XCTAssertEqual(SkyColors.refractionApparent(r["alt"].d), r["apparent"].d, accuracy: 1e-13)
        }
        for e in Self.fixture["elevation"].array {
            XCTAssertEqual(SunriseVantage.elevationAngle(observerM: e["observerM"].d, heightM: e["heightM"].d, distM: e["distM"].d),
                           e["deg"].d, accuracy: 1e-12)
        }
    }

    func testVantageSpotMatchesWebsite() {
        let vantage = Fixtures.horizon("horizon-jerusalem-vantage.json")
        let point = Fixtures.horizon("horizon-jerusalem-point.json")
        for s in Self.fixture["spots"].array {
            let az = s["az"].d
            let spot = NetzScene.vantage(vantage, sunriseAzDeg: az)
            XCTAssertEqual(spot.flatMap { p in vantage.points.firstIndex(of: p) }, s["vantage"].i, "spot at \(az)")
            XCTAssertEqual(SunriseVantage.entryAny(point.points[0], azDeg: az)?.azimuthDeg, s["pointEntryAz"].dOpt, "entry at \(az)")
        }
        XCTAssertNil(NetzScene.vantage(nil, sunriseAzDeg: 90))
    }

    func testGroundPixelMatchesWebsite() {
        for p in Self.fixture["groundPixels"].array {
            let got = TileMath.pixel(lat: p["lat"].d, lon: p["lon"].d, zoom: 14)
            XCTAssertEqual(got.key, TileKey(14, p["x"].i, p["y"].i), "tile of \(p["lat"].d), \(p["lon"].d)")
            XCTAssertEqual(got.index, p["i"].i, "pixel of \(p["lat"].d), \(p["lon"].d)")
        }
    }

    // MARK: Android's rules

    /// The horizon view's server horizon: the nearest point within half a degree, and the two around a direction.
    func testHorizonViewServerHorizon() {
        let point = Fixtures.horizon("horizon-jerusalem-point.json").points[0]
        let profile = point.sunrise!.filter { $0.isDem }.sorted { $0.azimuthDeg < $1.azimuthDeg }
        let server = ServerHorizon(point.sunrise)
        let a = profile[1].azimuthDeg, b = profile[2].azimuthDeg
        XCTAssertEqual(server.at(a + 0.01), profile[1])
        XCTAssertNil(ServerHorizon(nil).at(a))
        let mid = server.around((a + b) / 2)
        XCTAssertEqual(mid?.0, profile[1])
        XCTAssertEqual(mid?.1, profile[2])
        XCTAssertEqual(mid?.2 ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(HorizonScene.facing(90), .sunrise)
        XCTAssertEqual(HorizonScene.facing(-60), .sunset)
        // the day's anchor: all of it up to 1 degree above the ridge, none from 4
        let anchor = SunAnchor(bend: 0.3, ridge: 1)
        XCTAssertEqual(HorizonScene.anchorShare(1.5, anchor), 1)
        XCTAssertEqual(HorizonScene.anchorShare(3.5, anchor), 0.5, accuracy: 1e-12)
        XCTAssertEqual(HorizonScene.anchorShare(6, anchor), 0)
    }

    func testTerrainKey() {
        XCTAssertEqual(SunriseVantage.terrainKey(Fixtures.horizon("horizon-jerusalem-vantage.json")), "ce251f1e25_4f4ce687ec")
        XCTAssertEqual(SunriseVantage.terrainKey(Fixtures.horizon("horizon-jerusalem-point.json")), "-_dd6e40573a")
        XCTAssertNil(SunriseVantage.terrainKey(HorizonSet(mode: "point", points: [])))
        XCTAssertNil(SunriseVantage.terrainKey(nil))
        let odd = HorizonSet(mode: "point", points: [], terrain: .object(["layers": .string("a/b c.d")]))
        XCTAssertEqual(SunriseVantage.terrainKey(odd), "-_abcd")
    }

    func testPackedTiles() {
        for m in [-500.0, -12.25, 0, 0.25, 803.8, 8848.5, 15883.75] {
            XCTAssertEqual(Double(TileMath.unpackHeight(TileMath.packHeight(m))), (m * 4).rounded() / 4, accuracy: 1e-9)
        }
        XCTAssertEqual(TileMath.packHeight(-600), 0)
        XCTAssertEqual(TileMath.packHeight(20000), 65535)
        let px: [UInt32] = [0xFF000000, 0xFFFFFFFF, 0xFFF80000, 0xFF07E000, 0xFF0000F8]
        let packed = TileMath.packColours(px)
        XCTAssertEqual(packed[0], 1)                        // black stays distinct from "no imagery"
        XCTAssertEqual(packed.map(TileMath.unpackColour), [0xFF000008, 0xFFFFFFFF, 0xFFFF0000, 0xFF00E300, 0xFF0000FF])
        XCTAssertEqual(TileMath.unpackColour(0), 0)
    }

    func testCountdownPhases() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // a whole second
        let today = NetzDay(sunrise: t0, fromTerrain: true, chatzot: t0 + 6 * 3600, hatzotHalayla: t0 - 6 * 3600)
        let tomorrow = NetzDay(sunrise: t0 + 86400 + 60, fromTerrain: true, chatzot: t0 + 86400 + 6 * 3600, hatzotHalayla: t0 + 18 * 3600)

        func shown(_ now: Date) -> (NetzPhase, Int?) {
            let p = NetzCountdown.phase(today: today, tomorrow: tomorrow, now: now, beforeNoon: true)
            return (p, NetzCountdown.clock(p, now: now)?.totalSeconds)
        }
        // before sunrise: down, the seconds left rounded up, reaching 0 at the moment itself
        var (p, s) = shown(t0 - 1.7)
        XCTAssertEqual(p.day, today); XCTAssertFalse(p.countingUp); XCTAssertEqual(s, 2)
        (p, s) = shown(t0 - 1)
        XCTAssertEqual(s, 1)
        (p, s) = shown(t0 - 0.001)
        XCTAssertEqual(s, 1)
        // from sunrise until chatzot: up, whole seconds since
        (p, s) = shown(t0)
        XCTAssertTrue(p.countingUp); XCTAssertEqual(s, 0)
        (p, s) = shown(t0 + 3661.9)
        XCTAssertTrue(p.countingUp); XCTAssertEqual(s, 3661)
        let c = NetzCountdown.clock(p, now: t0 + 3661.9)!
        XCTAssertEqual([c.hours, c.minutes, c.seconds], [1, 1, 1])
        // from chatzot: down to tomorrow's
        (p, s) = shown(t0 + 6 * 3600)
        XCTAssertEqual(p.day, tomorrow); XCTAssertFalse(p.countingUp); XCTAssertEqual(s, 18 * 3600 + 60)
        // no sunrise today (polar): tomorrow's; neither: no clock
        let none = NetzDay(sunrise: nil, fromTerrain: false, chatzot: t0, hatzotHalayla: nil)
        XCTAssertEqual(NetzCountdown.phase(today: none, tomorrow: tomorrow, now: t0, beforeNoon: true).day, tomorrow)
        XCTAssertNil(NetzCountdown.clock(NetzCountdown.phase(today: none, tomorrow: none, now: t0, beforeNoon: true), now: t0))
        // the sky is never earlier than hatzot halayla before the counted sunrise
        let early = NetzCountdown.phase(today: today, tomorrow: tomorrow, now: t0 - 8 * 3600, beforeNoon: true)
        XCTAssertEqual(NetzCountdown.skyTime(early, now: t0 - 8 * 3600), today.hatzotHalayla)
        XCTAssertEqual(NetzCountdown.skyTime(early, now: t0 - 3600), t0 - 3600)
        XCTAssertEqual(SunriseKind(stored: "fullReveal"), .fullReveal)
        XCTAssertEqual(SunriseKind(stored: nil), .anyPeak)
        XCTAssertEqual(SunriseKind(stored: "other"), .anyPeak)
    }

    func testDaysFromTheCalendar() {
        let geo = GeoLocation(locationName: "Jerusalem", latitude: 31.778, longitude: 35.235, elevation: 754,
                              timeZone: TimeZone(identifier: "Asia/Jerusalem")!)
        let settings = ROYZmanimSettings(inIsrael: true)
        let date = PlainDate(string: "2026-12-03")!.localDate
        let terrain = ROYZmanimContext(settings: settings, horizon: Fixtures.horizon("horizon-jerusalem-point.json"))
        let cal = ROYZmanimCalendar(geoLocation: geo, context: terrain, localDate: date)

        let any = NetzCountdown.day(geoLocation: geo, context: terrain, date: date, kind: .anyPeak)
        XCTAssertTrue(any.fromTerrain)
        XCTAssertEqual(any.sunrise, cal.getHaNetz())
        XCTAssertEqual(any.chatzot, cal.getChatzot())
        XCTAssertEqual(any.hatzotHalayla, cal.getPreviousSolarMidnight())
        let full = NetzCountdown.day(geoLocation: geo, context: terrain, date: date, kind: .fullReveal)
        XCTAssertTrue(full.fromTerrain)
        XCTAssertEqual(full.sunrise, cal.getSunriseFullDisk())
        XCTAssertGreaterThan(full.sunrise!, any.sunrise!)

        // without terrain: from sea level (the website's fallback), and not from the terrain
        let plain = NetzCountdown.day(geoLocation: geo, context: .standard(settings), date: date, kind: .anyPeak)
        XCTAssertFalse(plain.fromTerrain)
        XCTAssertNotNil(plain.sunrise)
        XCTAssertNotEqual(plain.sunrise, any.sunrise)
    }

    // MARK: The panorama's geometry

    /// Tiles made on the fly from a height function of (lat, lon, distance from the observer in m).
    final class SyntheticTiles: PanoramaTileSource, @unchecked Sendable {
        let lat: Double, lon: Double
        let height: (Double) -> Double
        private let lock = NSLock()
        private(set) var asked: [TileKey] = []
        init(lat: Double, lon: Double, height: @escaping (Double) -> Double) { self.lat = lat; self.lon = lon; self.height = height }
        private func record(_ keys: [TileKey]) { lock.lock(); asked += keys; lock.unlock() }

        func prefetch(heights: [TileKey], imagery: [TileKey]) async -> FetchedTiles? {
            record(heights)
            var out: [TileKey: [UInt16]] = [:]
            let cosLat = cos(lat * DEG)
            for k in heights {
                let n = Double(256 << k.z)
                var t = [UInt16](repeating: TileMath.packHeight(0), count: 65536)
                for j in 0..<256 {
                    let gy = (Double(k.y * 256 + j) + 0.5) / n
                    let la = atan(sinh(.pi * (1 - 2 * gy))) / DEG
                    for i in 0..<256 {
                        let lo = (Double(k.x * 256 + i) + 0.5) / n * 360 - 180
                        let dy = (la - lat) * DEG * SunriseVantage.earthRadiusM, dx = (lo - lon) * DEG * SunriseVantage.earthRadiusM * cosLat
                        t[j * 256 + i] = TileMath.packHeight(height((dx * dx + dy * dy).squareRoot()))
                    }
                }
                out[k] = t
            }
            return FetchedTiles(heights: out, imagery: [:])
        }
    }

    func view(eye: Double, horizon: [HorizonPoint]? = nil) -> PanoramaView {
        PanoramaView(lat: 31.5, lon: 34.6, eyeM: eye, headingDeg: 95, centreAltDeg: 0, horizonFraction: 0.82, hFovDeg: 4,
                     width: 40, height: 120, horizon: horizon.map { HorizonProfile($0) })
    }

    /// The columns shared out among cores draw the same picture, pixel for pixel, as one thread drawing them in turn.
    func testPanoramaIsTheSameOnAnyNumberOfCores() async throws {
        let tiles = SyntheticTiles(lat: 31.5, lon: 34.6) { d in 300 + 250 * sin(d / 2500) + (d > 30_000 ? 700 : 0) }
        let v = PanoramaView(lat: 31.5, lon: 34.6, eyeM: 320, headingDeg: 95, centreAltDeg: 0, horizonFraction: 0.82, hFovDeg: 30,
                             width: 300, height: 200)
        let one = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, v, parallelism: 1))
        let many = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, v, parallelism: 7))
        XCTAssertTrue(one.skylineY.contains { $0 < Float(v.height - 1) }, "the terrain shows")
        XCTAssertEqual(one.argb, many.argb)
        XCTAssertEqual(one.skylineY, many.skylineY)
        XCTAssertEqual(one.ridgeDistM, many.ridgeDistM)
        XCTAssertEqual(one.ridgeHeightM, many.ridgeHeightM)
        XCTAssertEqual(one.eyeM, many.eyeM)
    }

    /// New air only redraws the haze: a retint is exactly a full render with that air, and keeps the terrain.
    func testRetintIsTheSameAsARenderWithTheNewAir() async throws {
        let tiles = SyntheticTiles(lat: 31.5, lon: 34.6) { d in 300 + 250 * sin(d / 2500) + (d > 30_000 ? 700 : 0) }
        var typical = PanoramaView(lat: 31.5, lon: 34.6, eyeM: 320, headingDeg: 95, centreAltDeg: 0, horizonFraction: 0.82, hFovDeg: 30,
                                   width: 300, height: 200)
        let first = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, typical))
        let hazy = SkyAir(aod: 0.6, relativeHumidity: 85, hazeDepthM: 1_800)
        let clear = SkyAir(aod: 0.04, relativeHumidity: 20)
        for air in [hazy, clear] {
            typical.air = air
            let full = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, typical))
            XCTAssertNotEqual(first.argb, full.argb, "the air shows")
            let re = try XCTUnwrap(PanoramaRenderer.retint(first, air: air))
            XCTAssertEqual(full.view, re.view)
            XCTAssertEqual(full.argb, re.argb)
            XCTAssertEqual(full.skylineY, re.skylineY)
            XCTAssertEqual(full.ridgeDistM, re.ridgeDistM)
            // and again from the retinted one, back to the first air
            XCTAssertEqual(first.argb, try XCTUnwrap(PanoramaRenderer.retint(re, air: .typical)).argb)
        }
    }

    func testFlatSeaShowsTheDip() async throws {
        let pano = try await XCTUnwrapAsync(await PanoramaRenderer.render(SyntheticTiles(lat: 31.5, lon: 34.6) { _ in 0 }, view(eye: 100)))
        // the sea's horizon: the highest standard-air elevation angle of the sea surface along the ray
        let dip = PanoramaRenderer.distances.map { SunriseVantage.elevationAngle(observerM: 100, heightM: 0, distM: $0) }.max()!
        XCTAssertEqual(dip, -0.2994, accuracy: 0.001)
        for az in [93.5, 95, 96.5] {
            XCTAssertEqual(try XCTUnwrap(pano.skylineAlt(azDeg: az)), dip, accuracy: 0.002, "at \(az)")
        }
        XCTAssertTrue(pano.complete)
        XCTAssertFalse(pano.argb.contains { $0 != 0 && $0 >> 24 != 0xFF }, "every pixel opaque or empty")
    }

    func testRidgeAtItsElevationAngle() async throws {
        let tiles = SyntheticTiles(lat: 31.5, lon: 34.6) { d in d > 20_000 ? 600 : 0 }
        let pano = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, view(eye: 100)))
        let first = PanoramaRenderer.distances.first { $0 > 20_000 }!
        let expected = SunriseVantage.elevationAngle(observerM: 100, heightM: 600, distM: first)
        let got = try XCTUnwrap(pano.skylineAlt(azDeg: 95))
        XCTAssertEqual(got, expected, accuracy: 0.02)
        let ridge = try XCTUnwrap(pano.ridge(azDeg: 95))
        XCTAssertEqual(ridge.distM, first, accuracy: 200)
        XCTAssertEqual(ridge.heightM, 600, accuracy: 1)
        // the projection and the skyline agree: the ridge's altitude projects onto the drawn skyline
        let p = try XCTUnwrap(pano.view.project(azDeg: 95, altDeg: got))
        XCTAssertEqual(p.y, pano.skyline(atX: p.x), accuracy: 0.05)
        XCTAssertEqual(pano.view.azimuth(atX: p.x), 95, accuracy: 1e-9)

        // the counted sunrise's marker sits on the ridge
        let m = try XCTUnwrap(NetzScene.riseMarker(in: pano, rise: (alt: 0.5, az: 95)))
        XCTAssertEqual(m.y, pano.skyline(atX: m.x), accuracy: 1e-9)
    }

    func testRaysStopPastTheServersRidge() async throws {
        // the server's horizon says the ridge is 20 km out in every direction drawn: the rays stop at 26 km, and fewer
        // tiles are asked for than marching the whole 150 km (Android d54c282)
        let profile = stride(from: 80.0, through: 110.0, by: 0.5).map { HorizonPoint.dem(azimuthDeg: $0, distanceKm: 20, heightM: 600) }
        let height: (Double) -> Double = { d in d > 20_000 ? 600 : 0 }
        let near = SyntheticTiles(lat: 31.5, lon: 34.6, height: height), far = SyntheticTiles(lat: 31.5, lon: 34.6, height: height)
        let a = try await XCTUnwrapAsync(await PanoramaRenderer.render(near, view(eye: 100, horizon: profile)))
        let b = try await XCTUnwrapAsync(await PanoramaRenderer.render(far, view(eye: 100)))
        XCTAssertLessThan(near.asked.count, far.asked.count)
        XCTAssertEqual(try XCTUnwrap(a.skylineAlt(azDeg: 95)), try XCTUnwrap(b.skylineAlt(azDeg: 95)), accuracy: 0.01)
        // near the ridge the heights are read at zoom 12 at least
        XCTAssertTrue(near.asked.contains { $0.z >= 12 })
        // a gap in the profile (over a degree between points) marches the whole way there
        let reach = try XCTUnwrap(PanoramaRenderer.Reach(HorizonProfile(profile)))
        XCTAssertEqual(try XCTUnwrap(reach.limitM(95)), 26_000, accuracy: 1e-6)
        XCTAssertNil(reach.limitM(120))
        XCTAssertEqual(try XCTUnwrap(reach.nearM(95.2)), 20_000, accuracy: 1e-6)
    }

    func testCameraAndSunDisc() async throws {
        let v = NetzScene.view(lat: 31.778, lon: 35.235, set: nil, vantage: nil, rise: (alt: -0.83, az: 116.43),
                               screenWidth: 1179, screenHeight: 2556)
        XCTAssertEqual(v.width, 720)
        XCTAssertEqual(v.height, 2556 * 720 / 1179)
        XCTAssertEqual(v.headingDeg, 116.4)
        XCTAssertEqual(v.centreAltDeg, (SkyColors.apparentAltitude(-0.83) * 20).rounded() / 20)
        XCTAssertEqual(v.hFovDeg, max(5, 14 * 720 / Double(v.height)))
        XCTAssertNil(v.eyeM)

        let set = Fixtures.horizon("horizon-jerusalem-vantage.json")
        let spot = try XCTUnwrap(NetzScene.vantage(set, sunriseAzDeg: 66))
        let fromSpot = NetzScene.view(lat: 31.778, lon: 35.235, set: set, vantage: spot, rise: (alt: 1, az: 66), screenWidth: 390, screenHeight: 844)
        XCTAssertEqual(fromSpot.lat, spot.lat); XCTAssertEqual(fromSpot.eyeM, spot.height)
        XCTAssertEqual(fromSpot.terrainKey, "ce251f1e25_4f4ce687ec")
        XCTAssertEqual(fromSpot.horizon, spot.sunrise)

        // the disc at a moment: where the Sun is seen in standard air, moved by the offset; none far below the horizon
        let tiles = SyntheticTiles(lat: 31.778, lon: 35.235) { _ in 0 }
        let ms = StarNightfall.morningSunAt(PlainDate(string: "2026-12-03")!, 31.778, 35.235, 0.5)
        let at = Date(timeIntervalSince1970: ms / 1000)
        let sun = NetzScene.sun(at: at, lat: 31.778, lon: 35.235)
        let pv = PanoramaView(lat: 31.778, lon: 35.235, eyeM: 760, headingDeg: sun.az, centreAltDeg: 0, horizonFraction: 0.82,
                              hFovDeg: 4, width: 40, height: 120)
        let pano = try await XCTUnwrapAsync(await PanoramaRenderer.render(tiles, pv))
        let disc = try XCTUnwrap(NetzScene.sunDisc(at: at, in: pano, lat: 31.778, lon: 35.235, offsetDeg: 0.1))
        let centre = try XCTUnwrap(pv.project(azDeg: sun.az, altDeg: SkyColors.apparentAltitude(sun.alt) + 0.1))
        XCTAssertEqual(disc.x, centre.x, accuracy: 1e-6)
        XCTAssertEqual(disc.y, centre.y, accuracy: 1e-6)
        XCTAssertEqual(disc.radiusY, disc.radius)
        XCTAssertNil(NetzScene.sunDisc(at: at - 3600, in: pano, lat: 31.778, lon: 35.235, offsetDeg: 0))
    }

    /// The Android app's sunOffset: at the counted sunrise the drawn Sun's top (any peak) or bottom (full reveal) is on the
    /// drawn ridge, moved at most a degree; nothing without a terrain sunrise.
    func testSunOffsetPutsTheLimbOnTheDrawnRidge() async throws {
        let lat = 31.778, lon = 35.235
        let ms = StarNightfall.morningSunAt(PlainDate(string: "2026-12-03")!, lat, lon, 0.3)
        let at = Date(timeIntervalSince1970: ms / 1000)
        let rise = NetzScene.sun(at: at, lat: lat, lon: lon)
        let pv = PanoramaView(lat: lat, lon: lon, eyeM: 760, headingDeg: rise.az, centreAltDeg: 0, horizonFraction: 0.82,
                              hFovDeg: 4, width: 40, height: 120)
        let pano = try await XCTUnwrapAsync(await PanoramaRenderer.render(SyntheticTiles(lat: lat, lon: lon) { _ in 700 }, pv))
        let ridge = try XCTUnwrap(pano.skylineAlt(azDeg: rise.az))
        let app = SkyColors.apparentAltitude(rise.alt), r = SkyColors.sunRadiusDeg
        func clamped(_ x: Double) -> Double { max(-NetzScene.maxSunOffsetDeg, min(NetzScene.maxSunOffsetDeg, x)) }
        XCTAssertEqual(NetzScene.sunOffset(in: pano, rise: rise, kind: .anyPeak, fromTerrain: true), clamped(ridge - r - app), accuracy: 1e-9)
        XCTAssertEqual(NetzScene.sunOffset(in: pano, rise: rise, kind: .fullReveal, fromTerrain: true), clamped(ridge + r - app), accuracy: 1e-9)
        XCTAssertLessThan(abs(ridge + r - app), NetzScene.maxSunOffsetDeg, "the full-reveal case is not clamped")
        XCTAssertEqual(NetzScene.sunOffset(in: pano, rise: rise, kind: .anyPeak, fromTerrain: false), 0)
    }

    /// The countdown before chatzot is known (a partial day): up from the sunrise while the Sun is east, then down to tomorrow's.
    func testPartialDayCountsUpUntilNoon() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let today = NetzDay(sunrise: t0, fromTerrain: true, chatzot: nil, hatzotHalayla: nil, partial: true)
        let tomorrow = NetzDay(sunrise: t0 + 86400, fromTerrain: true, chatzot: nil, hatzotHalayla: nil, partial: true)
        XCTAssertEqual(NetzCountdown.phase(today: today, tomorrow: tomorrow, now: t0 - 60, beforeNoon: true), NetzPhase(day: today, countingUp: false))
        XCTAssertEqual(NetzCountdown.phase(today: today, tomorrow: tomorrow, now: t0 + 60, beforeNoon: true), NetzPhase(day: today, countingUp: true))
        XCTAssertEqual(NetzCountdown.phase(today: today, tomorrow: tomorrow, now: t0 + 60, beforeNoon: false), NetzPhase(day: tomorrow, countingUp: false))
    }
}

/// XCTUnwrap for an async-produced optional.
func XCTUnwrapAsync<T>(_ v: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let x = try await v()
    return try XCTUnwrap(x, file: file, line: line)
}
