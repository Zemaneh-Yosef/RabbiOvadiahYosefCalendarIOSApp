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

    static func options(_ j: JSONValue?) -> RefractionLoader.Options {
        var o = RefractionLoader.Options()
        if let j = j {
            o.humidity = j["humidity"]?.bool ?? false
            o.seaSurface = j["seaSurface"]?.bool ?? false
            o.haze = j["haze"]?.bool ?? true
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

    static func noteKey(_ n: String) -> String { String(n.split(separator: ":", maxSplits: 1).first ?? "") }

    func check(_ place: RefractionFixtures.Place, _ scenario: String, _ run: Run, _ data: RefractionData, file: StaticString = #filePath, line: UInt = #line) throws {
        let g = try RefractionFixtures.golden(place.slug, scenario)
        var d: [String] = []
        let tag = "\(place.slug).\(scenario)"

        // the requests: the same URLs, and none outside the recordings
        XCTAssertEqual(run.replay.unknown, [], "\(tag): URLs not in the recordings", file: file, line: line)
        let asked = Set(run.replay.asked), want = Set((g["urls"]?.array ?? []).compactMap { $0.string })
        for u in want.subtracting(asked) { d.append("not asked: \(u.prefix(160))") }
        for u in asked.subtracting(want) { d.append("asked beyond the site: \(u.prefix(160))") }

        // the provider: every sunrise / sunset of the 33 days
        let from = PlainDate(string: g["from"]!.string!)!
        XCTAssertEqual(run.loader.yesterday(at: place.lon), from, "\(tag): yesterday", file: file, line: line)
        let table = data.provider.map { RefractionLoader.snapshot($0, from: from, days: 33) } ?? [:]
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
        if let gh = g["horizon"], gh != .null {
            guard let h = data.horizon, let hj = data.horizonJSON else { d.append("horizon: js has one, swift none"); return report(d, tag, file, line) }
            if gh["mode"]?.string != h.mode { d.append("horizon.mode") }
            if gh["points"]?.number != Double(h.points.count) { d.append("horizon.points: js \(String(describing: gh["points"])) swift \(h.points.count)") }
            if gh["area"]?["id"]?.string != h.area?.id { d.append("horizon.area") }
            if (gh["area"]?["polygons"]?.number ?? 0) != Double(h.area?.polygons?.count ?? 0) { d.append("horizon.area.polygons") }
            Self.diff(gh["terrain"], hj["terrain"], "horizon.terrain", into: &d)
            Self.diff(gh["first"]?["ground"], .number(h.points[0].ground), "horizon.first.ground", into: &d)
            Self.diff(gh["first"]?["height"], .number(h.points[0].height), "horizon.first.height", into: &d)
        } else if data.horizon != nil { d.append("horizon: swift has one, js none") }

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
        // first: empty storage; second: what the first stored, 30 minutes later (the stored forecast is current)
        let run = try makeRun(place)
        let first = await run.loader.load(place.lat, place.lon)
        try check(place, "first", run, first)
        run.replay.reset()
        run.clock.set(place.clock + 30 * 60 * 1000)
        let second = await run.loader.load(place.lat, place.lon)
        try check(place, "second", run, second)
        // the other scenarios, each from empty storage
        for (name, spec) in (place.scenarios ?? [:]).sorted(by: { $0.key < $1.key }) {
            let r = try makeRun(place)
            r.replay.failing = (spec["fail"]?.array ?? []).compactMap { $0.string }.compactMap { try? NSRegularExpression(pattern: $0) }
            let data = await r.loader.load(place.lat, place.lon, options: Self.options(spec))
            try check(place, name, r, data)
        }
    }

    func testJerusalem() async throws { try await runPlace("jerusalem") }
    func testBneiBrak() async throws { try await runPlace("bnei-brak") }
    func testDeadSea() async throws { try await runPlace("dead-sea") }
    func testLakewoodNWS() async throws { try await runPlace("lakewood") }
    func testLondon() async throws { try await runPlace("london") }
    func testMoscow() async throws { try await runPlace("moscow") }
}
