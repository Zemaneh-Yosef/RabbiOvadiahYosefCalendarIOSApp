import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// A transport from a closure (rate limits, a horizon still being computed).
struct FakeTransport: HTTPTransport {
    let handler: @Sendable (String) -> HTTPResponse
    func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse { handler(url) }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    func add(_ u: String) { lock.lock(); urls.append(u); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return urls }
}

final class DataLayerTests: XCTestCase {

    func jerusalem() throws -> RefractionFixtures.Place { try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("jerusalem") }) }

    func loader(_ place: RefractionFixtures.Place, cache: RefractionCache = MemoryRefractionCache(), status: RefractionStatus = RefractionStatus(),
                clock: TestClock? = nil) throws -> (RefractionLoader, Replay, TestClock) {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent(place.slug))
        ReplayURLProtocol.replay = replay
        let c = clock ?? TestClock(place.clock)
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()), userAgent: "ROYZmanimKit-tests",
                                  now: { c.now }, sleep: { _ in })
        return (RefractionLoader(environment: env, cache: cache, status: status), replay, c)
    }

    // ── Number and date helpers ──

    /// The forms the URLs and keys use (the recorded server requests in the other tests check them end to end).
    func testNumberAndDateHelpers() {
        XCTAssertEqual(String(format: "%.6f", -74.2097), "-74.209700")
        XCTAssertEqual(String(format: "%.5f", 40.7075), "40.70750")
        XCTAssertEqual(35.0.compactString, "35")
        XCTAssertEqual((-0.5).compactString, "-0.5")
        XCTAssertEqual((0.1 + 0.2).compactString, "0.30000000000000004")
        XCTAssertEqual((-190.0).wrappedDegrees, 170)
        XCTAssertEqual(720.5.wrappedDegrees, 0.5)
        XCTAssertEqual(UTCCalendar.dateString(epochMs: 1_796_271_753_355), "2026-12-03")
        XCTAssertEqual(UTCCalendar.epochMs(2000, 1, 1, 12), 946_728_000_000)
        XCTAssertEqual(UTCCalendar.parseInstant("2026-11-30T06:00:00Z"), 1_796_018_400_000)
        XCTAssertEqual(UTCCalendar.parseInstant("2026-11-30T08:00:00.500+02:00"), 1_796_018_400_500)
    }

    func testModelChoiceAndDomains() {
        XCTAssertEqual(OpenMeteoModels.choose(31.78, 35.22), "icon_seamless")
        XCTAssertEqual(OpenMeteoModels.choose(43.72, -79.43), "gem_seamless")      // Toronto
        XCTAssertEqual(OpenMeteoModels.choose(40.08, -74.21), "gfs_seamless")
        XCTAssertEqual(ModelRuns.forecastDomains(40.08, -74.21).map(\.domain), ["ncep_hrrr_conus", "ncep_gfs013", "ncep_gfs025"])
        XCTAssertEqual(ModelRuns.forecastDomains(51.57, -0.073).map(\.domain), ["dwd_icon", "dwd_icon_eu", "dwd_icon_d2", "ncep_gfs013", "ncep_gfs025"])
        XCTAssertEqual(ModelRuns.hazeDomains(31.78, 35.22).map(\.domain), ["cams_global", "cams_europe"])
        XCTAssertEqual(ClimateEnvelopeStore.cellId(31.78, 35.22), "30,35")
        XCTAssertEqual(ClimateEnvelopeStore.cellId(-33.9, 151.26), "-35,150")
    }

    // ── the three switches ──

    func testSwitchesOffFetchNothingOfTheirKind() async throws {
        let place = try jerusalem()
        func hosts(_ urls: [String]) -> [String] { urls.map { $0.components(separatedBy: "?")[0] } }

        var (l, r, _) = try loader(place)
        let noWeather = await l.load(place.lat, place.lon, options: .init(weather: false))
        XCTAssertNil(noWeather.provider)
        XCTAssertNil(noWeather.normals)
        XCTAssertNotNil(noWeather.horizon)
        XCTAssertNotNil(noWeather.haze)
        XCTAssertEqual(r.unknown, [])
        XCTAssertFalse(r.asked.contains { $0.contains("/v1/forecast") || $0.contains("/v1/archive") || $0.contains("path-profiles")
            || $0.contains("climate-envelope") || $0.contains("://api.open-meteo.com/data/") || $0.contains("weather.gov") }, "\(hosts(r.asked))")

        (l, r, _) = try loader(place)
        let noTerrain = await l.load(place.lat, place.lon, options: .init(terrain: false))
        XCTAssertNil(noTerrain.horizon)
        XCTAssertNotNil(noTerrain.provider)
        XCTAssertFalse(r.asked.contains { $0.contains("/v1/horizon") || $0.contains("/v1/terrain-version") })

        (l, r, _) = try loader(place)
        let noHaze = await l.load(place.lat, place.lon, options: .init(haze: false))
        XCTAssertNil(noHaze.haze)
        XCTAssertFalse(r.asked.contains { $0.contains("air-quality") || $0.contains("light-pollution") || $0.contains("haze-calibration")
            || $0.contains("GEFS") })

        (l, r, _) = try loader(place)
        let none = await l.load(place.lat, place.lon, options: .init(weather: false, terrain: false, haze: false))
        XCTAssertEqual(r.asked, [])
        XCTAssertNil(none.provider); XCTAssertNil(none.horizon); XCTAssertNil(none.haze)
    }

    // ── storage ──

    func testFileCacheKeepsTheSitesKeysAndServesTheNextLaunch() async throws {
        let place = try jerusalem()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("roy-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = TestClock(place.clock)
        let (l1, _, _) = try loader(place, cache: FileRefractionCache(directory: dir), clock: clock)
        let first = await l1.load(place.lat, place.lon)
        XCTAssertFalse(first.fromCache)

        let keys = Set(FileRefractionCache(directory: dir).allKeys())
        let id = "31.78330,35.21670"
        for k in ["refraction:v3:index", "refraction:v3:cells", "refraction:v3:\(id):forecast5", "refraction:v3:\(id):netz5", "refraction:v3:\(id):normals",
                  "refraction:v3:\(id):haze", "refraction:v3:\(id):sky", "refraction:v3:\(id):horizon:bare-earth-2",
                  "refraction:v3:reference:30,35:climate"] {
            XCTAssertTrue(keys.contains(k), "missing \(k) in \(keys.sorted())")
        }

        // a new launch (new loader, same directory) half an hour later: no forecast download
        clock.set(place.clock + 30 * 60 * 1000)
        let (l2, r2, _) = try loader(place, cache: FileRefractionCache(directory: dir), clock: clock)
        let cached = try XCTUnwrap(l2.readCached(place.lat, place.lon))
        XCTAssertNotNil(cached.horizon)
        XCTAssertNotNil(cached.forecast)
        XCTAssertNotNil(cached.provider)
        let second = await l2.load(place.lat, place.lon)
        XCTAssertTrue(second.fromCache)
        XCTAssertFalse(r2.asked.contains { $0.contains("/v1/forecast") || $0.contains("/v1/archive") || $0.contains("/v1/horizon") })
        let from = l2.yesterday(at: place.lon)
        let a = RefractionLoader.snapshot(first.provider!, from: from, days: 33), b = RefractionLoader.snapshot(second.provider!, from: from, days: 33)
        XCTAssertEqual(a, b)
        // a place a few metres off is served by the stored one, from the same copy in memory
        let near = try XCTUnwrap(l2.readCached(place.lat + 0.0001, place.lon + 0.0001))
        XCTAssertNotNil(near.forecast)
    }

    // ── status ──

    func testStatusSaysWhatLoadsAndWhatIsInUse() async throws {
        let place = try jerusalem()
        let status = RefractionStatus()
        let seen = Counter()
        status.addListener { seen.add($0) }
        let (l, _, _) = try loader(place, status: status)
        let data = await l.load(place.lat, place.lon)
        let s = status.place(place.lat, place.lon)
        XCTAssertFalse(s.isDownloading)
        XCTAssertNil(s.lastFailureAt)
        XCTAssertEqual(s.sources.forecast, "open-meteo-path")
        XCTAssertEqual(s.sources.model, "icon_seamless")
        XCTAssertEqual(s.sources.fallbackModel, "gfs_seamless")
        XCTAssertEqual(s.sources.horizon, "Jerusalem")
        XCTAssertEqual(s.sources.hazeForecast, "cams")
        XCTAssertTrue(s.sources.lightPollution)
        XCTAssertTrue(s.sources.climatology)
        XCTAssertEqual(s.sources, data.sources)
        XCTAssertGreaterThanOrEqual(seen.all.count, 2)                // started, finished
        XCTAssertTrue(seen.all.allSatisfy { $0 == "31.78330,35.21670" })
    }

    func testNWSGetsTheUserAgent() async throws {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("lakewood") })
        let (l, r, _) = try loader(place)
        r.failing = [try NSRegularExpression(pattern: "^https://api\\.open-meteo\\.com/v1/forecast\\?latitude=[^&]*,"),
                     try NSRegularExpression(pattern: "^https://hanetz\\.royzmanim\\.com/open-meteo/")]
        let data = await l.load(place.lat, place.lon)
        XCTAssertEqual(data.sources.forecast, "nws")
        let nws = r.headers.filter { $0.key.contains("weather.gov") }
        XCTAssertEqual(nws.count, 2)
        for (_, h) in nws { XCTAssertEqual(h["User-Agent"], "ROYZmanimKit-tests") }
    }

    // ── the server and Open-Meteo saying "wait" ──

    func testHorizonStillComputingAsksAgainLater() async throws {
        let t0 = 1_796_244_594_745.0
        let env = DataEnvironment(transport: FakeTransport { url in
            if url.contains("/v1/horizon") {
                return HTTPResponse(status: 503, body: Data(#"{"error":"computing","computing":true,"retryAfterS":42,"etaS":120}"#.utf8))
            }
            return HTTPResponse(status: 404, body: Data("{}".utf8))
        }, now: { t0 }, sleep: { _ in })
        let status = RefractionStatus()
        let l = RefractionLoader(environment: env, cache: MemoryRefractionCache(), status: status)
        let data = await l.load(31.7833, 35.2167, options: .init(weather: false, haze: false))
        XCTAssertNil(data.horizon)
        XCTAssertEqual(data.horizonRetryS, 42)
        XCTAssertEqual(data.recheckMs(now: t0), 60_000)          // 42 s, floored at a minute
        XCTAssertTrue(status.place(31.7833, 35.2167).waitingForHorizon)
        XCTAssertTrue(data.notes.contains { $0.hasPrefix("horizon: horizon: computing") }, "\(data.notes)")
    }

    func testLightPollutionComputingWaitsAndAsksAgain() async throws {
        let calls = Counter()
        let slept = Counter()
        let env = DataEnvironment(transport: FakeTransport { url in
            calls.add(url)
            if calls.all.count < 3 {
                return HTTPResponse(status: 503, body: Data(#"{"error":"computing","computing":true,"retryAfterS":20}"#.utf8))
            }
            return HTTPResponse(status: 200, body: Data(#"{"blpCdM2":0.5}"#.utf8))
        }, sleep: { s in slept.add("\(s)") })
        let j = try await LightPollutionClient.fetch(env, lat: 31.7833, lon: 35.2167)
        XCTAssertEqual(j["blpCdM2"]?.number, 0.5)
        XCTAssertEqual(calls.all.count, 3)
        XCTAssertEqual(slept.all, ["20.0", "20.0"])
    }

    func testLightPollutionComputingGivesUpAfterAMinute() async throws {
        let calls = Counter()
        let env = DataEnvironment(transport: FakeTransport { url in
            calls.add(url)
            return HTTPResponse(status: 503, body: Data(#"{"error":"computing","computing":true,"retryAfterS":25}"#.utf8))
        }, sleep: { _ in })
        do {
            _ = try await LightPollutionClient.fetch(env, lat: 31.7833, lon: 35.2167)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(messageOf(error), "light-pollution request failed: computing")
        }
        XCTAssertEqual(calls.all.count, 3)   // 25 + 25 s waited; a third wait would pass 60 s
    }

    func testOpenMeteo429BlocksFurtherRequestsUntilRetryAfter() async throws {
        let t0 = 1_796_244_594_745.0
        let clock = TestClock(t0)
        let calls = Counter()
        let env = DataEnvironment(transport: FakeTransport { url in
            guard url.hasPrefix("https://api.open-meteo.com/v1/") else { return HTTPResponse(status: 503, body: Data()) } // our own copy is down
            calls.add(url)
            return HTTPResponse(status: 429, headers: ["Retry-After": "120"], body: Data(#"{"error":true,"reason":"Too many requests"}"#.utf8))
        }, now: { clock.now }, sleep: { _ in })
        do {
            _ = try await env.openMeteoJSON("https://api.open-meteo.com/v1/forecast?x=1")
            XCTFail("no error")
        } catch let e as OpenMeteoRateLimitError {
            XCTAssertEqual(e.retryAfterS, 120)
        }
        let blocked = await env.openMeteoBlockedUntil()
        XCTAssertEqual(blocked, t0 + 120_000)
        // until then nothing is sent
        _ = try? await env.openMeteoJSON("https://api.open-meteo.com/v1/forecast?x=2")
        XCTAssertEqual(calls.all.count, 1)
        clock.set(t0 + 121_000)
        _ = try? await env.openMeteoJSON("https://api.open-meteo.com/v1/forecast?x=3")
        XCTAssertEqual(calls.all.count, 2)
    }

    func testShortRetryAfterIsWaitedOutThenRetried() async throws {
        let n = Counter()
        let env = DataEnvironment(transport: FakeTransport { url in
            n.add(url)
            if n.all.count == 1 { return HTTPResponse(status: 429, headers: ["retry-after": "5"], body: Data()) }
            if n.all.count == 2 { return HTTPResponse(status: 200, body: Data("Unexpected error while streaming data: timeoutReached".utf8)) }
            return HTTPResponse(status: 200, body: Data(#"{"ok":1}"#.utf8))
        }, now: { 0 }, sleep: { _ in })
        // two retries: the 429 (waited out), then the plain-text 200 (retried)
        let j = try await env.openMeteoJSON("https://api.open-meteo.com/v1/forecast?y=1", retries: 2)
        XCTAssertEqual(j["ok"]?.number, 1)
        XCTAssertEqual(n.all.count, 3)
    }

    // ── model runs ──

    func testRunStateFollowsTheModelRecords() async throws {
        let fetchedAt = 1_000_000_000_000.0
        let env = DataEnvironment(transport: FakeTransport { url in
            // a run made available an hour after the fetch, every 6 h
            HTTPResponse(status: 200, body: Data(#"{"last_run_availability_time":\#(Int(fetchedAt / 1000) + 3600),"update_interval_seconds":21600}"#.utf8))
        }, now: { fetchedAt + 2 * 3_600_000 }, sleep: { _ in })
        let s = await env.runState([ModelRuns.Domain(host: "https://api.open-meteo.com/data/", domain: "dwd_icon")], fetchedAt: fetchedAt, fallbackTtlMs: 3 * 3_600_000)
        XCTAssertFalse(s.current)
        XCTAssertEqual(s.nextCheckAt, fetchedAt + 3_600_000 + 21_600_000)
        let offline = DataEnvironment(transport: FakeTransport { _ in HTTPResponse(status: 500, body: Data()) }, now: { fetchedAt + 3_600_000 }, sleep: { _ in })
        let o = await offline.runState(ModelRuns.forecastDomains(31.78, 35.22), fetchedAt: fetchedAt, fallbackTtlMs: 3 * 3_600_000)
        XCTAssertTrue(o.current)
        XCTAssertEqual(o.nextCheckAt, fetchedAt + 3 * 3_600_000)
    }

    // ── ground height ──

    func testGroundHeightFromTheServersTileElseAWS() async throws {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent("ground-height"))
        ReplayURLProtocol.replay = replay
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()), now: { 0 }, sleep: { _ in })
        // expected values decoded independently (Python's zlib) from the same tiles
        let h = try await GroundHeight.fetch(env, lat: 31.7833, lon: 35.2167)
        XCTAssertEqual(h, 798.5)
        replay.failing = [try NSRegularExpression(pattern: "terrain-tiles")]
        let aws = try await GroundHeight.fetch(env, lat: 31.7833, lon: 35.2167)
        XCTAssertEqual(aws, 800.5546875)
        XCTAssertEqual(replay.unknown, [])
    }

    func testAreaContainsUsesTheOutline() throws {
        // a 1 x 1 degree square with a hole in the middle quarter
        let area: JSONValue = .object([
            "bbox": .array([0, 0, 1, 1].map { .number($0) }),
            "polygons": .array([.array([
                .array([0, 0, 1, 0, 1, 1, 0, 1].map { .number($0) }),
                .array([0.25, 0.25, 0.75, 0.25, 0.75, 0.75, 0.25, 0.75].map { .number($0) }),
            ])]),
        ])
        XCTAssertTrue(HorizonClient.areaContains(area, lat: 0.1, lon: 0.1))
        XCTAssertFalse(HorizonClient.areaContains(area, lat: 0.5, lon: 0.5))
        XCTAssertFalse(HorizonClient.areaContains(area, lat: 1.5, lon: 0.5))
    }
}
