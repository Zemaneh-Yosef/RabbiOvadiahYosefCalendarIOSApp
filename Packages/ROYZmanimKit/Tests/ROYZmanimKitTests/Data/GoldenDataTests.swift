import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// The Swift loader against the website's own loadRefraction (Fixtures/generate/refraction/generate-data.mjs), both replaying the
/// same recorded responses with the same frozen clock: the same URLs asked (none outside the recordings), and the same
/// specs for every sunrise / sunset, horizon, normals, haze and schedule.
final class GoldenDataTests: XCTestCase {

    struct Run {
        let loader: RefractionLoader
        let replay: Replay
        let clock: TestClock
        let cache: MemoryRefractionCache
    }

    func makeRun(_ place: RefractionFixtures.Place, cache: MemoryRefractionCache = MemoryRefractionCache()) throws -> Run {
        let replay = try Replay(directory: RefractionFixtures.recorded.appendingPathComponent(place.slug))
        ReplayURLProtocol.replay = replay
        let clock = TestClock(place.clock)
        let env = DataEnvironment(transport: URLSessionTransport(session: ReplayURLProtocol.session()),
                                  userAgent: "ROYZmanimKit-tests", now: { clock.now }, sleep: { _ in })
        return Run(loader: RefractionLoader(environment: env, cache: cache, status: RefractionStatus()), replay: replay, clock: clock, cache: cache)
    }

    /// As the website's run asked: quick, with the place's own base level, and the visible sunset's air too.
    static func options(_ place: RefractionFixtures.Place, _ j: JSONValue? = nil) -> RefractionLoader.Options {
        var o = RefractionLoader.Options()
        o.quick = true
        o.heightM = place.elevation
        o.visibleSunsetAir = true
        if let j = j {
            o.humidity = j["humidity"]?.bool ?? false
            o.seaSurface = j["seaSurface"]?.bool ?? false
            o.haze = j["haze"]?.bool ?? true
            o.force = j["force"]?.bool ?? false
        }
        return o
    }

    // ── comparison ──

    /// Equal to the last few bits: V8's exp / log / pow and the platform's libm differ by an ulp now and then (seen in the
    /// sunset-air correction's pressures), nothing else differs.
    static func close(_ a: Double, _ b: Double) -> Bool { a == b || abs(a - b) <= 1e-12 * max(1, abs(a), abs(b)) }

    /// Field-by-field differences between the site's JSON and the Swift value's, numbers within 1e-9 (relative).
    /// `ignore`: keys the site keeps that the Swift types leave out (the server's lat / lon on each profile).
    static func diff(_ js: JSONValue?, _ sw: JSONValue?, _ path: String, ignore: Set<String> = [], into out: inout [String]) {
        switch (js, sw) {
        case (nil, nil), (.null?, nil), (nil, .null?): return
        case (.number(let a)?, .number(let b)?): if !close(a, b) { out.append("\(path): js \(a) swift \(b)") }
        case (.object(let a)?, .object(let b)?):
            for k in Set(a.keys).union(b.keys) where !ignore.contains(k) {
                // JS null and an absent Swift optional are the same thing
                if (a[k] == nil || a[k] == .null) && (b[k] == nil || b[k] == .null) { continue }
                diff(a[k], b[k], "\(path).\(k)", ignore: ignore, into: &out)
            }
        case (.array(let a)?, .array(let b)?):
            if a.count != b.count { out.append("\(path): js \(a.count) items, swift \(b.count)"); return }
            for i in 0..<a.count { diff(a[i], b[i], "\(path)[\(i)]", ignore: ignore, into: &out) }
        default:
            if js != sw { out.append("\(path): js \(String(describing: js).prefix(120)) swift \(String(describing: sw).prefix(120))") }
        }
    }

    static func json<T: Encodable>(_ v: T) -> JSONValue { (try? JSONValue.encode(v)) ?? .null }

    static func sourceOf(_ s: AtmosphereSpec?) -> String {
        guard let s = s else { return "standard" }
        if s.path != nil { return (s.key ?? "").hasPrefix("srv|climatology") ? "climatology" : "forecast-path" }
        return s.source == "forecast" ? "forecast-point" : "normals"
    }

    static func seriesSummary(_ s: HazeSeries?) -> JSONValue {
        guard let s = s else { return .null }
        var sum = 0.0, n = 0
        for v in s.aod { if let v = v { sum += v; n += 1 } }
        var sample: [String: JSONValue] = [:]
        var i = 0
        let stride = max(1, s.aod.count / 40)
        while i < s.aod.count { sample[String(i)] = s.aod[i].map { .number($0) } ?? .null; i += stride }
        sample[String(s.aod.count - 1)] = s.aod.last!.map { .number($0) } ?? .null
        return .object(["lat": .number(s.lat), "lon": .number(s.lon), "t0": .number(s.t0), "step": .number(s.step), "count": .number(Double(s.aod.count)),
                        "nonNull": .number(Double(n)), "sum": .number(Double(String(format: "%.6f", sum))!), "sample": .object(sample)])
    }

    /// The generator's profileSummary.
    static func summary(_ e: [HorizonPoint]?) -> JSONValue {
        guard let e = e, !e.isEmpty else { return .null }
        func sum(_ f: (HorizonPoint) -> Double) -> JSONValue { .number(Double(String(format: "%.6f", e.reduce(0) { $0 + f($1) }))!) }
        func pairs(_ f: @escaping (HorizonPoint) -> [[Double]]?) -> JSONValue { sum { (f($0) ?? []).reduce(0) { $0 + 1000 + $1[0] + $1[1] } } }
        return .array([.number(Double(e.count)), sum { $0.azimuthDeg }, sum { $0.distanceKm ?? 0 }, sum { $0.heightM ?? 0 }, sum { $0.floorM ?? 1e5 },
                       pairs { $0.alternates }, pairs { $0.baseCandidates }])
    }

    static func checkHorizon(_ gh: JSONValue?, _ h: HorizonSet?, _ what: String, into d: inout [String]) {
        guard let gh = gh, gh != .null else { if h != nil { d.append("\(what): swift has one, js none") }; return }
        guard let h = h else { d.append("\(what): js has one, swift none"); return }
        diff(gh["mode"], .string(h.mode), "\(what).mode", into: &d)
        diff(gh["points"], .number(Double(h.points.count)), "\(what).points", into: &d)
        diff(gh["id"], h.id.map { .string($0) }, "\(what).id", into: &d)
        diff(gh["window"]?["from"], h.window.map { .string($0.from) }, "\(what).window.from", into: &d)
        diff(gh["window"]?["to"], h.window.map { .string($0.to) }, "\(what).window.to", into: &d)
        for (k, v) in [("needed", h.needed), ("hasBase", h.hasBase), ("baseLeftOut", h.baseLeftOut)] where gh[k]?.bool != (v ?? false) {
            d.append("\(what).\(k): js \(String(describing: gh[k])) swift \(String(describing: v))")
        }
        if gh["area"]?["id"]?.string != h.area?.id { d.append("\(what).area") }
        if (gh["area"]?["polygons"]?.number ?? 0) != Double(h.area?.polygons?.count ?? 0) { d.append("\(what).area.polygons") }
        diff(gh["terrain"], h.terrain, "\(what).terrain", into: &d)
        diff(gh["first"]?["ground"], .number(h.points[0].ground), "\(what).first.ground", into: &d)
        diff(gh["first"]?["height"], .number(h.points[0].height), "\(what).first.height", into: &d)
        if let g = gh["profiles"] { diff(g, .array(h.points.map { .array([summary($0.sunrise), summary($0.sunset)]) }), "\(what).profiles", into: &d) }
        if let g = gh["lowest"] { diff(g, .array(h.points.map { json($0.lowest) }), "\(what).lowest", into: &d) }
        if let g = gh["wins"] { diff(g, .array(h.points.map { json($0.wins) }), "\(what).wins", into: &d) }
    }

    /// Every sunrise / sunset of the 33 days, and the visible ones' own air.
    static func table(_ p: AtmosphereProvider?, from: PlainDate) -> ProviderSnapshot {
        guard let p = p else { return [:] }
        var t = RefractionLoader.snapshot(p, from: from, days: 33)
        for i in 0..<33 {
            let date = from.adding(days: i)
            for ev in [SolarEvent.sunrise, .sunset] { if let s = p.visibleAir(on: date, event: ev) { t[VisibleAirProvider.key(date, ev)] = s } }
        }
        return t
    }

    static func noteKey(_ n: String) -> String { String(n.split(separator: ":", maxSplits: 1).first ?? "") }

    func check(_ place: RefractionFixtures.Place, _ scenario: String, _ run: Run, _ data: RefractionData, whole: HorizonSet?, file: StaticString = #filePath, line: UInt = #line) throws {
        let g = try RefractionFixtures.golden(place.slug, scenario)
        var d: [String] = []
        let tag = "\(place.slug).\(scenario)"

        // the requests: the same URLs, and none outside the recordings
        XCTAssertEqual(run.replay.unknown, [], "\(tag): URLs not in the recordings", file: file, line: line)
        let asked = Set(run.replay.asked.flatMap(Replay.points)), want = Set((g["urls"]?.array ?? []).compactMap { $0.string }.flatMap(Replay.points))
        for u in want.subtracting(asked) { d.append("not asked: \(u.prefix(400))") }
        for u in asked.subtracting(want) { d.append("asked beyond the site: \(u.prefix(400))") }

        // the provider: every sunrise / sunset of the 33 days
        let from = PlainDate(string: g["from"]!.string!)!
        XCTAssertEqual(run.loader.yesterday(at: place.lon), from, "\(tag): yesterday", file: file, line: line)
        let table = Self.table(data.provider, from: from)
        let gs = g["specs"]?.object ?? [:]
        XCTAssertFalse(gs.isEmpty && data.provider != nil, "\(tag): golden has no specs", file: file, line: line)
        XCTAssertEqual(table.count, gs.count, "\(tag): specs", file: file, line: line)
        XCTAssertFalse(asked.isEmpty, "\(tag): nothing asked", file: file, line: line)
        for k in Set(gs.keys).union(table.keys).sorted() {
            Self.diff(gs[k], table[k].map(Self.json), "specs[\(k)]", ignore: ["lat", "lon"], into: &d)
            let src = Self.sourceOf(table[k])
            if let want = g["sources"]?[k]?.string, want != src { d.append("source \(k): js \(want) swift \(src)") }
        }

        // the rest of the result
        Self.diff(g["normals"], data.normals.map(Self.json), "normals", into: &d)
        Self.diff(g["netzFetchedAt"], data.netzFetchedAt.map { .number($0) }, "netzFetchedAt", into: &d)
        Self.diff(g["forecastFetchedAt"], data.forecastFetchedAt.map { .number($0) }, "forecastFetchedAt", into: &d)
        if g["fromCache"]?.bool != data.fromCache { d.append("fromCache: js \(String(describing: g["fromCache"])) swift \(data.fromCache)") }
        Self.diff(g["nextCheckAt"], data.nextCheckAt.map { .number($0) }, "nextCheckAt", into: &d)
        Self.diff(g["retryAt"], data.retryAt.map { .number($0) }, "retryAt", into: &d)
        Self.diff(g["horizonRetryS"], data.horizonRetryS.map { .number($0) }, "horizonRetryS", into: &d)
        Self.diff(g["recheckMs"], .number(data.recheckMs(now: run.clock.now)), "recheckMs", into: &d)
        let jsNotes = (g["notes"]?.array ?? []).compactMap { $0.string }.map(Self.noteKey).sorted()
        let swNotes = data.notes.map(Self.noteKey).sorted()
        if jsNotes != swNotes { d.append("notes: js \(jsNotes) swift \(swNotes) (\(data.notes))") }

        // horizon
        Self.checkHorizon(g["part"], data.loadRest == nil ? nil : data.horizon, "part", into: &d)
        Self.checkHorizon(g["horizon"], whole, "horizon", into: &d)
        let own = whole.flatMap { run.loader.ownBases.find(place.lat, place.lon, heightM: place.elevation, set: $0) }
        if let go = g["own"], go != .null {
            guard let o = own else { d.append("own: js has one, swift none"); return report(d, tag, file, line) }
            for (k, v) in [("lat", o.point.lat), ("lon", o.point.lon), ("height", o.point.height), ("ground", o.point.ground)] { Self.diff(go[k], .number(v), "own.\(k)", into: &d) }
            Self.diff(go["base"], o.base.map { .string($0) }, "own.base", into: &d)
            Self.diff(go["sunrise"], Self.summary(o.point.sunrise), "own.sunrise", into: &d)
            Self.diff(go["sunset"], Self.summary(o.point.sunset), "own.sunset", into: &d)
        } else if own != nil { d.append("own: swift has one, js none") }

        // haze
        if let gz = g["haze"], gz != .null {
            guard let z = data.haze else { d.append("haze: js has it, swift none"); return report(d, tag, file, line) }
            Self.diff(gz["normals"], Self.seriesSummary(z.normals), "haze.normals", into: &d)
            Self.diff(gz["forecast"], Self.seriesSummary(z.forecast), "haze.forecast", into: &d)
            Self.diff(gz["normalsRange"], .array(z.normalsRange.map { .string($0) }), "haze.normalsRange", into: &d)
            Self.diff(gz["source"], .string(z.source), "haze.source", into: &d)
            Self.diff(gz["blpCdM2"], z.blpCdM2.map { .number($0) }, "haze.blpCdM2", into: &d)
            Self.diff(gz["forecastFetchedAt"], z.forecastFetchedAt.map { .number($0) }, "haze.forecastFetchedAt", into: &d)
            Self.diff(gz["forecastSource"], z.forecastSource.map { .string($0) }, "haze.forecastSource", into: &d)
            Self.diff(gz["aodScale"], z.aodScale.map { .number($0) }, "haze.aodScale", into: &d)
        } else if data.haze != nil { d.append("haze: swift has it, js none") }
        report(d, tag, file, line)
    }

    func report(_ d: [String], _ tag: String, _ file: StaticString, _ line: UInt) {
        XCTAssert(d.isEmpty, "\(tag): \(d.count) differences:\n" + d.prefix(25).joined(separator: "\n"), file: file, line: line)
    }

    // ── the places ──

    func runPlace(_ slugPrefix: String) async throws {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix(slugPrefix) })
        func load(_ run: Run, _ scenario: String?, _ options: RefractionLoader.Options) async throws {
            let data = await run.loader.load(place.lat, place.lon, options: options)
            let whole = data.loadRest == nil ? data.horizon : await data.loadRest!()
            if let s = scenario { try check(place, s, run, data, whole: whole) }
        }
        // first: empty storage; second: what the first stored, 30 minutes later (the stored forecast is current)
        let run = try makeRun(place)
        try await load(run, "first", Self.options(place))
        run.replay.reset()
        run.clock.set(place.clock + 30 * 60 * 1000)
        try await load(run, "second", Self.options(place))
        // the other scenarios, each from empty storage, or half an hour after an ordinary load
        for (name, spec) in (place.scenarios ?? [:]).sorted(by: { $0.key < $1.key }) {
            let r = try makeRun(place)
            if spec["after"] != nil {
                try await load(r, nil, Self.options(place))
                r.replay.reset()
                r.clock.set(place.clock + 30 * 60 * 1000)
            }
            r.replay.failing = (spec["fail"]?.array ?? []).compactMap { $0.string }.compactMap { try? NSRegularExpression(pattern: $0) }
            try await load(r, name, Self.options(place, spec))
        }
    }

    /// Open-Meteo's 429 in the middle of a load: the stored forecast is used and kept, and nothing more is asked until the wait is over.
    func testARateLimitKeepsTheStoredForecast() async throws {
        final class Limited: HTTPTransport, @unchecked Sendable {
            static let api = "https://api.open-meteo.com/v1/"
            let replay: HTTPTransport, lock = NSLock()
            private var n = 0
            init(_ replay: HTTPTransport) { self.replay = replay }
            var count: Int { lock.lock(); defer { lock.unlock() }; return n }
            private func add() { lock.lock(); n += 1; lock.unlock() }
            func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse {
                if url.hasPrefix(Self.api) { add(); return HTTPResponse(status: 429, headers: ["Retry-After": "3600"], body: Data(#"{"error":true}"#.utf8)) }
                if url.contains("/open-meteo/") { return HTTPResponse(status: 503, body: Data()) }
                return try await replay.get(url, headers: headers, timeout: timeout)
            }
        }
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("lakewood") })
        let run = try makeRun(place)
        var o = Self.options(place)
        o.quick = false
        o.visibleSunsetAir = false
        let before = await run.loader.load(place.lat, place.lon, options: o)
        let net = Limited(URLSessionTransport(session: ReplayURLProtocol.session())), now = place.clock + 30 * 60 * 1000
        let later = RefractionLoader(environment: DataEnvironment(transport: net, now: { now }, sleep: { _ in }), cache: run.cache, status: RefractionStatus())
        o.force = true
        let after = await later.load(place.lat, place.lon, options: o)
        XCTAssert(after.notes.contains { $0.hasPrefix("path forecast download failed; using the stored one") }, "\(after.notes)")
        XCTAssertEqual(after.forecastFetchedAt, place.clock)
        XCTAssertTrue(after.fromCache)
        XCTAssertEqual(later.readStored(place.lat, place.lon, ownAir: [.sunrise]).cached?.forecast?.fetchedAt, place.clock, "not overwritten")
        let from = run.loader.yesterday(at: place.lon)
        func paths(_ d: RefractionData) -> [String: String] { Self.table(d.provider, from: from).compactMapValues { $0.key }.filter { $0.value.hasPrefix("om|") } }
        XCTAssertGreaterThanOrEqual(paths(before).count, 12)
        XCTAssertEqual(paths(before), paths(after))
        let asked = net.count
        o.force = false
        _ = await later.load(place.lat, place.lon, options: o)
        XCTAssertEqual(net.count, asked, "the wait isn't over")
    }

    /// A download with something missing (the lakes' ground): used with the stored forecast, which is kept.
    func testAPartialDownloadDoesNotReplaceTheStoredForecast() async throws {
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("dead-sea") })
        let run = try makeRun(place)
        var o = Self.options(place)
        o.quick = false
        _ = await run.loader.load(place.lat, place.lon, options: o)
        let next = try makeRun(place, cache: run.cache)
        next.clock.set(place.clock + 30 * 60 * 1000)
        next.replay.failing = try ["open-meteo/v1/air", "/v1/elevation\\?.*31\\.1152"].map { try NSRegularExpression(pattern: $0) }
        o.force = true
        let after = await next.loader.load(place.lat, place.lon, options: o)
        XCTAssert(after.notes.contains { $0.hasPrefix("path forecast incomplete; the stored one (30 min old) fills in and is kept") }, "\(after.notes)")
        XCTAssertEqual(after.forecastFetchedAt, next.clock.now, "the new one is in use")
        XCTAssertEqual(next.loader.readStored(place.lat, place.lon, ownAir: [.sunrise]).cached?.forecast?.fetchedAt, place.clock, "the stored one is kept")
    }

    /// The visible sunset's own air is off in the app: nothing is asked or stored for it, and the rest is the same.
    func testVisibleSunsetAirIsOff() async throws {
        XCTAssertFalse(RefractionLoader.visibleSunsetAir)
        let place = try XCTUnwrap(try RefractionFixtures.places().first { $0.slug.hasPrefix("jerusalem") })
        for scenario in ["first", "hosted"] {
            let run = try makeRun(place), g = try RefractionFixtures.golden(place.slug, scenario)
            run.replay.failing = (place.scenarios?[scenario]?["fail"]?.array ?? []).compactMap { $0.string }.compactMap { try? NSRegularExpression(pattern: $0) }
            var o = Self.options(place)
            o.visibleSunsetAir = RefractionLoader.visibleSunsetAir
            let data = await run.loader.load(place.lat, place.lon, options: o)
            let from = PlainDate(string: g["from"]!.string!)!, got = Self.table(data.provider, from: from)
            let want = (g["specs"]?.object ?? [:]).filter { !$0.key.hasSuffix("|shkiya") }
            XCTAssertEqual(Set(got.keys), Set(want.keys), scenario)
            XCTAssert(got.keys.contains { $0.hasSuffix("|netz") }, scenario)
            var d: [String] = []
            for (k, v) in want { Self.diff(v, got[k].map(Self.json), "specs[\(k)]", ignore: ["lat", "lon"], into: &d) }
            report(d, "sunset air off, \(scenario)", #filePath, #line)
            let stored = run.loader.readStored(place.lat, place.lon, ownAir: [.sunrise]).cached?.netz
            XCTAssertNotNil(stored, scenario)
            XCTAssertFalse((stored?.table.keys.map { $0 } ?? []).contains { $0.hasSuffix("|shkiya") }, scenario)
        }
    }

    func testJerusalem() async throws { try await runPlace("jerusalem") }
    func testBneiBrak() async throws { try await runPlace("bnei-brak") }
    func testDeadSea() async throws { try await runPlace("dead-sea") }
    func testLakewoodNWS() async throws { try await runPlace("lakewood") }
    func testLondon() async throws { try await runPlace("london") }
    func testMoscow() async throws { try await runPlace("moscow") }
}
