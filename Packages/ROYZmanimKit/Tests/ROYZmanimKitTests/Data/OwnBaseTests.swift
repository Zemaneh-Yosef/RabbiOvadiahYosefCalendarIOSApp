import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The base level from the candidates for a person's own place (/v1/base; own-base-jerusalem.json, as the server sent them, cut to
/// the directions of these dates), against the website's getBaseLevelFromSet with them (astro-ownbase.json), and the elevation switch.
final class OwnBaseTests: XCTestCase {
    /// Answers every request the same; counts them.
    final class OneAnswer: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [String] = [], status: Int, body: Data
        init(status: Int = 200, body: Data) { self.status = status; self.body = body }
        var asked: [String] { lock.lock(); defer { lock.unlock() }; return urls }
        func answer(_ s: Int, _ b: Data) { lock.lock(); status = s; body = b; lock.unlock() }
        private func next(_ url: String) -> HTTPResponse { lock.lock(); defer { lock.unlock() }; urls.append(url); return HTTPResponse(status: status, body: body) }
        func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse { next(url) }
    }

    let lat = 31.778, lon = 35.235, eye = 754.0
    let clock = TestClock(1_796_200_000_000)
    let answer = try! Data(contentsOf: RefractionFixtures.root.appendingPathComponent("own-base-jerusalem.json"))
    /// The area's horizon, as from the same terrain as the answer.
    lazy var set: HorizonSet = {
        var s = Fixtures.horizon("horizon-jerusalem-vantage.json")
        s.terrain = .object(["base": try! JSONValue.parse(answer)["terrain"]!["base"]!])
        return s
    }()

    func geo(_ height: Double) -> GeoLocation {
        GeoLocation(locationName: "Jerusalem", latitude: lat, longitude: lon, elevation: height, timeZone: TimeZone(identifier: "Asia/Jerusalem")!)
    }
    func bases(_ net: OneAnswer, _ cache: RefractionCache) -> OwnBases {
        let clock = self.clock
        return OwnBases(environment: DataEnvironment(transport: net, now: { clock.now }, sleep: { _ in }), cache: cache)
    }

    func testMatchesTheWebsite() async throws {
        let own = bases(OneAnswer(body: answer), MemoryRefractionCache())
        let problem = await own.load(lat, lon, heightM: eye, set: set, announce: false)
        XCTAssertNil(problem)
        let mine = try XCTUnwrap(own.find(lat, lon, heightM: eye, set: set))
        for c in Fixtures.json("astro-ownbase.json")["cases"].array {
            let calc = TestAir.calc(geo(eye), c["air"].s), ev = SolarEvent(rawValue: c["event"].s)!
            for (name, o) in [("own", mine), ("vantage", nil)] as [(String, OwnBase?)] {
                let what = "\(c["air"].s) \(c["date"].s) \(ev) \(name)"
                let b = try XCTUnwrap(calc.getBaseLevelFromSet(TestAir.date(c["date"].s), geo(eye), set, ev, azimuthDeg: c["azimuth"].d, own: o), what)
                assertClose(b.baseM, c[name]["baseM"].d, 1e-6, "base level m", what)
                assertClose(b.eyeM, c[name]["eyeM"].d, 0, "base level m", what)
                assertClose(b.aboveM, c[name]["aboveM"].d, 1e-6, "base level m", what)
                assertClose(b.horizonKm, c[name]["horizonKm"].d, 0, "base level km", what)
                assertClose(b.fromKm, c[name]["fromKm"].d, 1e-12, "base level km", what)
            }
        }
    }

    func testKeptAcrossLaunchesAndAskedOnce() async throws {
        let net = OneAnswer(body: answer), cache = MemoryRefractionCache()
        let first = bases(net, cache)
        _ = await first.load(lat, lon, heightM: eye, set: set, announce: false)
        _ = await first.load(lat, lon, heightM: eye, set: set, announce: false)
        _ = await first.load(lat + 0.0001, lon, heightM: eye, set: set, announce: false) // a GPS fix 11 m away
        XCTAssertEqual(net.asked.count, 1)
        XCTAssertTrue(net.asked[0].hasSuffix("/v1/base?lat=31.778000&lon=35.235000&height=754&v=\(set.terrain!["base"]!.string!)"), net.asked[0])
        _ = RefractionStore(cache: cache) // a new launch sweeps old entries: not this one
        let later = bases(net, cache)
        XCTAssertNotNil(later.find(lat, lon, heightM: eye, set: set))
        XCTAssertNil(later.find(lat, lon, heightM: eye + 10, set: set))
        XCTAssertNil(later.find(lat + 0.001, lon, heightM: eye, set: set))
    }

    /// The own base level can't be had: a horizon that came without its points' candidates is asked for again with them; one kept for
    /// another height stands in, and saves that.
    func testWithoutItTheHorizonIsAskedForWithBaseLevels() async throws {
        final class Server: HTTPTransport, @unchecked Sendable {
            let lock = NSLock(), full: Data, bare: Data, base: @Sendable (String) -> Data?
            private var urls: [String] = []
            init(full: Data, bare: Data, base: @escaping @Sendable (String) -> Data?) { self.full = full; self.bare = bare; self.base = base }
            var asked: [String] { lock.lock(); defer { lock.unlock() }; return urls }
            private func answer(_ url: String) -> HTTPResponse {
                lock.lock(); defer { lock.unlock() }
                if url.contains("/v1/horizon?") { urls.append(url); return HTTPResponse(status: 200, body: url.contains("&base=0") ? bare : full) }
                if url.contains("/v1/base?"), let b = base(url) { return HTTPResponse(status: 200, body: b) }
                return HTTPResponse(status: 500, body: Data("{}".utf8))
            }
            func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse { answer(url) }
        }
        var o = try XCTUnwrap(try JSONValue.encode(set).object)
        o["hasBase"] = .bool(true)
        o["area"] = try JSONValue.parse(Data(#"{"id":"jerusalem","name":"Jerusalem","bbox":[31.6,35.0,32.0,35.4]}"#.utf8))
        let full = try JSONEncoder().encode(JSONValue.object(o))
        o["baseLeftOut"] = .bool(true)
        o["points"] = .array((o["points"]?.array ?? []).map { p in
            var p = p.object!
            for ev in ["sunrise", "sunset"] { if let es = p[ev]?.array { p[ev] = .array(es.map { e in var e = e.object!; e["baseCandidates"] = nil; return .object(e) }) } }
            return .object(p)
        })
        let bare = try JSONEncoder().encode(JSONValue.object(o))
        var options = RefractionLoader.Options(weather: false, haze: false)
        options.heightM = eye
        let clock = self.clock, answer = self.answer
        func loader(_ s: Server) -> RefractionLoader {
            RefractionLoader(environment: DataEnvironment(transport: s, now: { clock.now }, sleep: { _ in }), cache: MemoryRefractionCache(), status: RefractionStatus())
        }
        let down = Server(full: full, bare: bare) { _ in nil }
        let got = await loader(down).load(lat, lon, options: options)
        XCTAssertEqual(down.asked.map { $0.contains("&base=0") }, [true, false])
        XCTAssert(got.notes.contains { $0.hasPrefix("base level") }, "\(got.notes)")
        XCTAssertNotEqual(got.horizon?.baseLeftOut, true)
        XCTAssert(got.horizon?.points.contains { ($0.sunrise ?? []).contains { !($0.baseCandidates ?? []).isEmpty } } ?? false)

        let onlyThis = Server(full: full, bare: bare) { $0.contains("height=754") ? answer : nil }
        let l = loader(onlyThis)
        _ = await l.load(lat, lon, options: options)
        options.heightM = eye + 3
        let other = await l.load(lat, lon, options: options)
        XCTAssertEqual(onlyThis.asked.count, 1)
        XCTAssertNotNil(l.ownBases.standIn(lat, lon, set: try XCTUnwrap(other.horizon)))
    }

    func testAFailureIsNotRepeatedAtOnce() async {
        let net = OneAnswer(status: 500, body: Data("{}".utf8)), own = bases(net, MemoryRefractionCache())
        let problem = await own.load(lat, lon, heightM: eye, set: set, announce: false)
        XCTAssertNotNil(problem)
        _ = await own.load(lat, lon, heightM: eye, set: set, announce: false)
        XCTAssertEqual(net.asked.count, 1)
        clock.set(clock.now + 10 * 60 * 1000)
        net.answer(200, answer)
        _ = await own.load(lat, lon, heightM: eye, set: set, announce: false)
        XCTAssertNotNil(own.find(lat, lon, heightM: eye, set: set))
    }

    /// The calendar takes it as soon as it is here, without new weather or terrain data; the visible sunrise isn't traced again.
    /// The elevation switch: sea-level times when off, the same visible sunrise either way, with the data kept.
    func testTheCalendarAndTheElevationSwitch() async throws {
        let own = bases(OneAnswer(body: answer), MemoryRefractionCache())
        let on = ROYZmanimSettings(elevationChoice: .userOn, inIsrael: true), off = ROYZmanimSettings(elevationChoice: .userOff, inIsrael: true)
        let context = ROYZmanimContext(settings: on, horizon: set, ownBases: own)
        let date = PlainDate(string: "2026-12-03")!.localDate
        let cal = ROYZmanimCalendar(geoLocation: geo(eye), context: context, localDate: date)
        let c = Fixtures.json("astro-ownbase.json")["cases"].array.first { $0["air"].s == "standard" && $0["date"].s == "2026-12-03" && $0["event"].s == "sunrise" }!
        XCTAssertEqual(try XCTUnwrap(cal.baseLevelDayInfo).sunriseBaseM, c["vantage"]["baseM"].d, accuracy: 0.1)
        let netz = try XCTUnwrap(cal.getHaNetz())
        _ = await own.load(lat, lon, heightM: eye, set: set, announce: false)
        XCTAssertEqual(try XCTUnwrap(cal.baseLevelDayInfo).sunriseBaseM, c["own"]["baseM"].d, accuracy: 0.1)
        XCTAssertTrue(cal.hasVisibleSunrise)

        let flat = ROYZmanimCalendar(geoLocation: geo(0), context: context.with(settings: off), localDate: date)
        XCTAssertTrue(flat.hasVisibleSunrise, "traced already")
        XCTAssertEqual(flat.getHaNetz(), netz)
        XCTAssertNil(flat.baseLevelDayInfo)
        XCTAssertEqual(flat.getListedSunset(), flat.getSeaLevelSunset())
    }

    /// An answer isn't held once it is in (a city's horizon as JSON is about 57 MB); askers at the same time share one request.
    func testFinishedRequestsAreForgotten() async throws {
        let memo = RequestMemo(), made = Counter()
        let ask: @Sendable () async throws -> JSONValue = { made.add(); try await Task.sleep(nanoseconds: 50_000_000); return .bool(true) }
        async let a = memo.value("u", ask)
        async let b = memo.value("u", ask)
        _ = try await (a, b)
        XCTAssertEqual(made.count, 1)
        _ = try await memo.value("u", ask)
        XCTAssertEqual(made.count, 2)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}
