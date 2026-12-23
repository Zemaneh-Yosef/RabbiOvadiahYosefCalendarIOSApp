import Foundation

/// The air along the whole line of sight from Open-Meteo (open-meteo-path.js): for each sunrise and sunset of the next
/// 16 days, model temperature profiles (2 m plus pressure levels) at 0, 10, 25, 50, 100, 150, 200, 300 and 400 km along
/// the Sun's direction, from the model chosen for the place (OpenMeteoModels), GFS where it ends; never a mix within
/// one event. Sea-surface temperatures from the marine API where asked for.
final class OpenMeteoPathAtmosphere: @unchecked Sendable {
    static let forecastURL = "https://api.open-meteo.com/v1/forecast"
    static let marineURL = "https://marine-api.open-meteo.com/v1/marine"
    static let distancesKm: [Double] = [0, 10, 25, 50, 100, 150, 200, 300, 400]
    static let defaultLevelsMb = [1000, 975, 950, 925, 900, 850, 800, 700]
    static let gemLevelsMb = [1015, 1000, 985, 970, 950, 925, 900, 875, 850, 800, 700]
    static let highLevelsMb = [600, 500]
    static let highGroundM = 2000.0
    /// How far ahead each chosen model reaches at the least (hours): the fallback is asked only from a day before.
    static let reachHours: [String: Double] = ["icon_seamless": 160, "gem_seamless": 216]
    static let quotaMargin = 100.0

    struct Options {
        var days = 16
        var humidity = false
        var seaSurfaceTemperature = false
        var sunsetAirCorrection = true
        var retries = 1
        var timeout: TimeInterval = 60
    }

    struct Series {
        var times: [Double]
        var cols: [String: [Double?]]
        var elevation: Double?
        var levels: [Int]
        var cell: [Double]?
    }

    struct Fan { let event: SolarEvent; let az: Double; let idx: [Int] }

    let env: DataEnvironment
    let latitude: Double, longitude: Double
    let options: Options
    let model: String
    let fbModel: String?
    private(set) var fans: [Fan] = []
    private(set) var fc: [Series] = []
    private(set) var fb: [Series] = []
    private(set) var marine: [Int: Series] = [:]
    private(set) var water: Set<Int> = []
    private(set) var stamp = ""
    private(set) var fetchedAt = 0.0
    private(set) var coverage: (start: Double, end: Double)? = nil
    private(set) var lastError: Error? = nil
    private(set) var cell: [Double]? = nil
    private var high = false
    private let lock = NSLock()
    private var built: [String: AtmosphereSpec?] = [:]
    private var usedModel: [String: String] = [:]

    private init(env: DataEnvironment, lat: Double, lon: Double, options: Options) {
        self.env = env
        self.latitude = lat
        self.longitude = lon
        self.options = options
        self.model = OpenMeteoModels.choose(lat, lon)
        let fallback = OpenMeteoModels.fallbackModel
        self.fbModel = fallback != model ? fallback : nil
    }

    static func create(_ env: DataEnvironment, _ lat: Double, _ lon: Double, options: Options) async throws -> OpenMeteoPathAtmosphere {
        let a = OpenMeteoPathAtmosphere(env: env, lat: lat, lon: lon, options: options)
        try await a.refresh()
        return a
    }

    private func levelsFor(_ m: String) -> [Int] {
        (m.range(of: "^(cmc_)?gem", options: .regularExpression) != nil ? Self.gemLevelsMb : Self.defaultLevelsMb) + (high ? Self.highLevelsMb : [])
    }

    private static func toSeries(_ json: JSONValue, _ levels: [Int]) -> [Series] {
        let arr = json.array ?? [json]
        return arr.map { j in
            var cols: [String: [Double?]] = [:]
            for (k, v) in j["hourly"]?.object ?? [:] { cols[k] = v.numbers }
            let has: (String) -> Bool = { (cols[$0] ?? []).contains { $0 != nil } }
            let cell: [Double]? = { if let a = j["latitude"]?.number, let b = j["longitude"]?.number { return [a, b] }; return nil }()
            return Series(times: (cols["time"] ?? []).map { $0 ?? .nan }, cols: cols, elevation: j["elevation"]?.number,
                          levels: levels.filter { has("temperature_\($0)hPa") && has("geopotential_height_\($0)hPa") }, cell: cell)
        }
    }

    func refresh() async throws {
        do { try await refreshNow() } catch { lastError = error; throw error }
    }

    private func refreshNow() async throws {
        let now = env.now()
        let days = max(1, min(options.days, 16))
        let span = Double(days + 1) * 86_400_000, t0 = now - 86_400_000
        var ptsBuild: [(Double, Double)] = [(latitude, longitude)]
        var newFans: [Fan] = []
        for event in [SolarEvent.sunrise, .sunset] {
            for frac in [0.25, 0.75] {
                let az = OpenMeteoModels.eventAzimuth(latitude, t0 + span * frac, event)
                let idx = Self.distancesKm.map { d -> Int in
                    if d == 0 { return 0 }
                    ptsBuild.append(OpenMeteoModels.destination(latitude, longitude, az, d * 1000))
                    return ptsBuild.count - 1
                }
                newFans.append(Fan(event: event, az: az, idx: idx))
            }
        }
        let pts = ptsBuild
        let lats = pts.map { String(format: "%.4f", $0.0) }.joined(separator: ","), lons = pts.map { String(format: "%.4f", $0.1) }.joined(separator: ",")
        let humidity = options.humidity
        let past = OpenMeteoModels.pastDays(latitude, longitude, nowMs: now)
        let fetchModel: (String, (start: Double, end: Double)?) async throws -> [Series] = { [self] m, range in
            let lv = levelsFor(m)
            var hourly = ["temperature_2m", "surface_pressure"] + lv.map { "temperature_\($0)hPa" } + lv.map { "geopotential_height_\($0)hPa" }
            if humidity { hourly += ["dew_point_2m"] + lv.map { "relative_humidity_\($0)hPa" } }
            let when = range.map { "&start_date=\(UTCCalendar.dateString(epochMs: $0.start))&end_date=\(UTCCalendar.dateString(epochMs: $0.end))" } ?? "&past_days=\(past)&forecast_days=\(days)"
            let url = "\(Self.forecastURL)?latitude=\(lats)&longitude=\(lons)&hourly=\(hourly.joined(separator: ","))\(when)&timeformat=unixtime&timezone=GMT"
                + "&cell_selection=nearest" + (m == "best_match" ? "" : "&models=\(m)")
            let s = Self.toSeries(try await env.openMeteoJSON(url, retries: options.retries, timeout: options.timeout), lv)
            if s.count != pts.count { throw DataError.message("Open-Meteo returned \(s.count) locations, expected \(pts.count)") }
            if s[0].times.isEmpty { throw DataError.message("Open-Meteo returned no hourly data for \(m)") }
            return s
        }
        let fetchMarine: ([Int]) async throws -> [Int: Series] = { [self] idx in
            let murl = "\(Self.marineURL)?latitude=\(idx.map { String(format: "%.4f", pts[$0].0) }.joined(separator: ","))"
                + "&longitude=\(idx.map { String(format: "%.4f", pts[$0].1) }.joined(separator: ","))"
                + "&hourly=sea_surface_temperature&past_days=1&forecast_days=\(min(days, 8))&timeformat=unixtime&timezone=GMT"
            let ms = Self.toSeries(try await env.openMeteoJSON(murl, retries: options.retries, timeout: options.timeout), [])
            var out: [Int: Series] = [:]
            for (k, i) in idx.enumerated() where k < ms.count {
                if !ms[k].times.isEmpty && (ms[k].cols["sea_surface_temperature"] ?? []).contains(where: { $0 != nil }) { out[i] = ms[k] }
            }
            return out
        }

        let reach = Self.reachHours[model]
        let fbRange: (start: Double, end: Double)? = fbModel != nil && reach != nil ? (now + (reach! - 24) * 3_600_000, t0 + span - 86_400_000) : nil
        func cost(_ m: String, _ d: Double) -> Double {
            let vars = Double(2 + levelsFor(m).count * (humidity ? 3 : 2) + (humidity ? 1 : 0))
            return Double(pts.count) * max(1, vars / 10) * max(1, d / 14)
        }
        let forecastCost = cost(model, Double(days + past))
            + (fbModel != nil ? cost(fbModel!, fbRange.map { ($0.end - $0.start) / 86_400_000 + 1 } ?? Double(days + past)) : 0)
        let callsLeft = await env.openMeteoCallsLeft()
        let marineAtOnce = options.seaSurfaceTemperature && callsLeft >= forecastCost + Double(pts.count) + Self.quotaMargin

        // Promise.allSettled of the three
        async let ra: Result<[Series], Error> = { do { return .success(try await fetchModel(model, nil)) } catch { return .failure(error) } }()
        async let rb: Result<[Series], Error> = { [fbModel] in
            guard let fbm = fbModel else { return .success([]) }
            do { return .success(try await fetchModel(fbm, fbRange)) } catch { return .failure(error) }
        }()
        async let rc: Result<[Int: Series]?, Error> = {
            guard marineAtOnce else { return .success(nil) }
            do { return .success(try await fetchMarine(Array(0..<pts.count))) } catch { return .failure(error) }
        }()
        let (a, b, c) = await (ra, rb, rc)
        if case .failure(let e) = a, (fbModel == nil || { if case .failure = b { return true }; return false }()) { throw e }
        var newFc: [Series] = { if case .success(let v) = a { return v }; return [] }()
        var newFb: [Series] = { if case .success(let v) = b { return v }; return [] }()
        var fbWhole = false
        var lastErr: Error? = { if case .failure(let e) = a { return e }; if case .failure(let e) = b { return e }; return nil }()
        if let fbm = fbModel, let fbr = fbRange, newFc.isEmpty || (newFc[0].times.last ?? 0) * 1000 < fbr.start {
            do {
                newFb = try await fetchModel(fbm, nil)
                fbWhole = true
            } catch {
                lastErr = error
                if newFc.isEmpty { throw error }
            }
        }
        if !high && (newFc + newFb).contains(where: { ($0.elevation ?? -.infinity) > Self.highGroundM }) {
            high = true
            let fcEmpty = newFc.isEmpty, fbEmpty = newFb.isEmpty, whole = fbWhole, curFc = newFc, curFb = newFb
            async let a2: Result<[Series], Error> = {
                if fcEmpty { return .success(curFc) }
                do { return .success(try await fetchModel(model, nil)) } catch { return .failure(error) }
            }()
            async let b2: Result<[Series], Error> = { [fbModel] in
                guard !fbEmpty, let fbm = fbModel else { return .success(curFb) }
                do { return .success(try await fetchModel(fbm, whole ? nil : fbRange)) } catch { return .failure(error) }
            }()
            let (x, y) = await (a2, b2)
            switch x { case .success(let v): newFc = v; case .failure(let e): lastErr = e }
            switch y { case .success(let v): newFb = v; case .failure(let e): lastErr = e }
        }
        let any = newFc.isEmpty ? newFb : newFc
        let newWater = Set((0..<pts.count).filter { any[$0].elevation == 0 })
        var newMarine: [Int: Series] = [:]
        if options.seaSurfaceTemperature && !newWater.isEmpty {
            do {
                switch c {
                case .failure(let e): throw e
                case .success(let v): if let v = v { newMarine = v } else { newMarine = try await fetchMarine(newWater.sorted()) }
                }
            } catch { lastErr = error }
        }
        let ends = [newFc, newFb].filter { !$0.isEmpty }.map { $0[0].times }
        commit(fans: newFans, fc: newFc, fb: newFb, marine: newMarine, water: newWater, now: now, any: any, ends: ends, lastErr: lastErr)
    }

    private func commit(fans newFans: [Fan], fc newFc: [Series], fb newFb: [Series], marine newMarine: [Int: Series], water newWater: Set<Int>,
                        now: Double, any: [Series], ends: [[Double]], lastErr: Error?) {
        lock.lock(); defer { lock.unlock() }
        fans = newFans; fc = newFc; fb = newFb; marine = newMarine; water = newWater; built = [:]; usedModel = [:]
        fetchedAt = now
        cell = any[0].cell
        coverage = (ends.map { $0.first! }.min()! * 1000, ends.map { $0.last! }.max()! * 1000)
        stamp = ends.map { ($0.first!).compactString }.joined(separator: ".")
        lastError = lastErr
    }

    /// value of an hourly column at time t (epoch ms), linear; NaN outside or at gaps
    private static func at(_ s: Series, _ name: String, _ t: Double) -> Double {
        guard let col = s.cols[name], !s.times.isEmpty else { return .nan }
        let x = (t / 1000 - s.times[0]) / 3600
        if x < 0 || x > Double(s.times.count - 1) { return .nan }
        let i = min(Int(x.rounded(.down)), s.times.count - 2), f = x - Double(i)
        let a = i < col.count ? col[i] : nil, b = i + 1 < col.count ? col[i + 1] : nil
        guard let av = a, let bv = b else { return f < 0.5 ? (a ?? .nan) : (b ?? .nan) }
        return av + (bv - av) * f
    }

    private func sstAt(_ s: Series, _ t: Double) -> Double {
        let v = Self.at(s, "sea_surface_temperature", t)
        if v.isFinite { return v }
        let col = s.cols["sea_surface_temperature"] ?? []
        var i = col.count - 1
        while i >= 0 { if let c = col[i], t > s.times[i] * 1000 { return c }; i -= 1 }
        return .nan
    }

    private func profileFrom(_ s: Series?, _ i: Int, _ t: Double, _ distanceKm: Double) -> PathProfile? {
        guard let s = s else { return nil }
        let t2 = Self.at(s, "temperature_2m", t), ps = Self.at(s, "surface_pressure", t)
        guard t2.isFinite, ps.isFinite, let elev = s.elevation else { return nil }
        let h0 = elev + 2
        var lv = [ProfileLevel(h: h0, t: t2, p: ps)]
        if options.humidity { let td = Self.at(s, "dew_point_2m", t); if td.isFinite { lv[0].td = td } }
        for p in s.levels {
            if Double(p) >= ps { continue }
            let z = Self.at(s, "geopotential_height_\(p)hPa", t), tp = Self.at(s, "temperature_\(p)hPa", t)
            guard z.isFinite, tp.isFinite else { return nil }
            if z > h0 + 1 {
                var l = ProfileLevel(h: z, t: tp, p: Double(p))
                if options.humidity { let rh = Self.at(s, "relative_humidity_\(p)hPa", t); if rh.isFinite { l.rh = rh } }
                lv.append(l)
            }
        }
        var prof = PathProfile(distanceKm: distanceKm, levels: lv)
        if water.contains(i) {
            prof.water = true
            let sst = marine[i].map { sstAt($0, t) } ?? .nan
            if sst.isFinite { prof.skinC = sst }
        }
        return prof
    }

    func spec(_ date: PlainDate, _ event: SolarEvent, _ place: ProviderPlace?) -> AtmosphereSpec? {
        let k = "\(date.year)-\(date.month)-\(date.day)|\(event.rawValue)"
        lock.lock(); defer { lock.unlock() }
        if let hit = built[k] { return hit }
        var res: AtmosphereSpec? = nil
        let t = OpenMeteoModels.eventTime(date, place?.latitude ?? latitude, place?.longitude ?? longitude, event)
        if let cov = coverage, t.isFinite, t >= cov.start, t <= cov.end {
            let az = OpenMeteoModels.eventAzimuth(latitude, t, event)
            let fan = fans.filter { $0.event == event }.reduce(nil as Fan?) { b, f in
                guard let b = b else { return f }
                return abs(f.az - az) < abs(b.az - az) ? f : b
            }!
            for (series, name) in [(fc, model), (fb, fbModel ?? "")] where !series.isEmpty {
                let path = fan.idx.enumerated().map { n, i in profileFrom(series[i], i, t, Self.distancesKm[n]) }
                guard path.allSatisfy({ $0 != nil }) else { continue }
                let air = options.sunsetAirCorrection
                    ? OpenMeteoModels.sunsetAirModel(name, event: event, lat: latitude, lon: longitude, t: t, fetchedAt: fetchedAt) : nil
                let p = path.map { $0! }
                let final = air.map { DataSunsetAir.correctPath(p, $0) } ?? p
                if DataGuard.pathProblem(final) != nil { continue }
                res = AtmosphereSpec(path: final, key: "om|\(name)|\(stamp)|\(k)\(options.humidity ? "|h" : "")\(air.map { "|air-\($0)1" } ?? "")")
                usedModel[k] = name
                break
            }
        }
        built[k] = res
        return res
    }

    func modelOf(_ date: PlainDate, _ event: SolarEvent) -> String? {
        lock.lock(); defer { lock.unlock() }
        return usedModel["\(date.year)-\(date.month)-\(date.day)|\(event.rawValue)"]
    }

    var provider: AtmosphereProvider { ClosureAtmosphereProvider { [self] d, e, p in spec(d, e, p) } }
}
