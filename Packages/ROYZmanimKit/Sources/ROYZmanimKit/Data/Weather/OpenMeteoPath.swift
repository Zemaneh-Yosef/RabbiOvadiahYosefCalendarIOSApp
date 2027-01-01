import Foundation

/// A point the air is wanted for. `groundM`: the ground's height there (nil: our terrain's). `dates`: the only dates it is wanted on
/// (nil: all).
struct AirObserver {
    let lat, lon: Double
    var groundM: Double? = nil
    var dates: [PlainDate]? = nil
}

/// The model's answer for one of its cells, or for a point blended from several.
struct WeatherSeries: Sendable {
    var times: [Double]
    var cols: [String: [Double?]]
    var elevation: Double?
    /// The pressure levels it has any value at.
    var levels: [Int]
    /// The centre of the cell the model answered from, not the point asked.
    var cell: [Double]?
    /// Of a path's point: how much of it the model has as water, 0 to 1.
    var waterShare = 0.0

    /// Whether the model has a cell (asked for at its own height) as water: Open-Meteo gives those the height 0.
    var isWater: Bool { elevation == 0 }
}

/// Weather cells already asked for, by model, dates, variables and place: what one atmosphere asked serves another loaded with it.
final class WeatherCells: @unchecked Sendable {
    typealias Cell = (answer: Task<[WeatherSeries], Error>, index: Int)
    private let lock = NSLock()
    private var cells: [String: Cell] = [:]

    /// The answers for `keys`; those not asked for yet are, by `ask`, in parts of `size` in their order. One that fails is asked for
    /// again the next time.
    func get(_ keys: [String], size: Int, ask: ([String]) -> @Sendable () async throws -> [WeatherSeries]) -> [Cell] {
        lock.lock(); defer { lock.unlock() }
        for part in keys.filter({ cells[$0] == nil }).chunked(size) {
            let load = ask(part)
            let answer = Task { do { return try await load() } catch { self.forget(part); throw error } }
            for (i, k) in part.enumerated() { cells[k] = (answer, i) }
        }
        return keys.map { cells[$0]! }
    }

    private func forget(_ keys: [String]) { lock.lock(); defer { lock.unlock() }; for k in keys { cells[k] = nil } }
}

/// The air along the whole line of sight from Open-Meteo (open-meteo-path.js): for each sunrise and sunset of the days ahead
/// (OpenMeteoModels.forecastDays), model temperature profiles (2 m plus pressure levels) at 0, 10, 25, 50, 100, 150, 200, 300 and
/// 400 km along the Sun's direction, from the model chosen for the place, GFS where it ends; never a mix within one event.
///
/// Points from 10 km on are asked for at the corners of a lattice as fine as the model's cells and blended between them, so that no
/// step across a cell's edge changes the whole column; from 200 km on the nearest corner does. The observer's own column is one
/// cell's, at the ground's real height. Water cells that are lakes are put at the lake's height. See CALCULATION-INVARIANTS.md.
final class OpenMeteoPathAtmosphere: @unchecked Sendable {
    static let forecastURL = "https://api.open-meteo.com/v1/forecast"
    static let marineURL = "https://marine-api.open-meteo.com/v1/marine"
    static let distancesKm: [Double] = [0, 10, 25, 50, 100, 150, 200, 300, 400]
    static let defaultLevelsMb = [1000, 975, 950, 925, 900, 850, 800, 700]
    static let gemLevelsMb = [1015, 1000, 985, 970, 950, 925, 900, 875, 850, 800, 700]
    /// Added where the ground along the paths is above highGroundM: there 700 mb leaves a column with its 2 m air alone.
    static let highLevelsMb = [600, 500]
    static let highGroundM = 2000.0
    /// How far ahead each chosen model reaches at the least (hours): the fallback is asked only from a day before.
    static let reachHours: [String: Double] = ["icon_seamless": 160, "gem_seamless": 216]
    /// Points from this far to nearestKm are blended between the model's cells.
    static let blendKm = 10.0
    static let nearestKm = 200.0
    static let maxCoords = GroundHeights.maxCoords
    static let maxDays = 16
    private static let hourMs = 3_600_000.0, dayMs = 86_400_000.0
    /// Where a water cell's ground is looked at, in cells from its middle.
    private static let lakeSamples: [(Double, Double)] = {
        let thirds: [Double] = [-1.0 / 3, 0, 1.0 / 3]
        return thirds.flatMap { y in thirds.map { x in (y, x) } }
    }()
    /// Open-Meteo's temperature_2m.
    private static let sensorM = 2.0
    private static let celsiusZeroK = 273.15
    /// The gas constant of dry air as open-meteo-path.js has it.
    private static let rDry = 287.05

    struct Options {
        /// nil: OpenMeteoModels.forecastDays.
        var days: Int? = nil
        var humidity = false
        var seaSurfaceTemperature = false
        var sunsetAirCorrection = true
        var retries = 1
        var timeout: TimeInterval = 60
        /// Cells already asked for by atmospheres loaded together.
        var shared: WeatherCells? = nil
    }

    private struct Fan { let observer: Int; let event: SolarEvent; let az: Double; let idx: [Int] }
    private typealias Range = (start: Double, end: Double)

    /// What a download gave.
    private struct Loaded {
        let fc, fb: [WeatherSeries]
        let marine: [Int: WeatherSeries]
        let water: Set<Int>
        let stamp: String
        let coverage: Range
        let problem: Error?
        let cell: [Double]?
    }

    let env: DataEnvironment
    let observers: [AirObserver]
    let events: [SolarEvent]
    let options: Options
    let model: String
    let fbModel: String?
    let fetchedAt: Double
    private let days: Int
    private let window: Range
    private let lastEvent: Double
    private let pts: [(Double, Double)]
    private let distOf: [Double]
    private let fans: [Fan]
    private let cells: WeatherCells
    private var loaded: Loaded!
    private let lock = NSLock()
    private var built: [String: AtmosphereSpec?] = [:]
    private var usedModel: [String: String] = [:]
    /// Which observer each date is read at (dates given: that one's).
    private let observerOn: [PlainDate: Int]

    var latitude: Double { observers[0].lat }
    var longitude: Double { observers[0].lon }
    var cell: [Double]? { loaded.cell }
    var lastError: Error? { loaded.problem }

    // ── making one ──

    /// The air along the paths of a place's sunrises and sunsets.
    static func create(_ env: DataEnvironment, _ lat: Double, _ lon: Double, options: Options) async throws -> OpenMeteoPathAtmosphere {
        try await begin(env, [AirObserver(lat: lat, lon: lon)], [.sunrise, .sunset], options).value
    }

    /// The air along the paths of the visible sunrises (sunsets), each day's from its own vantage point (`ofDay`). The first requests
    /// are laid out before this returns, so that several begun one after another share their cells in that order.
    static func beginSpots(_ env: DataEnvironment, _ spots: [AirObserver], _ event: SolarEvent, options: Options) -> Task<OpenMeteoPathAtmosphere, Error> {
        begin(env, spots, [event], options)
    }

    private static func begin(_ env: DataEnvironment, _ observers: [AirObserver], _ events: [SolarEvent], _ options: Options) -> Task<OpenMeteoPathAtmosphere, Error> {
        let a = OpenMeteoPathAtmosphere(env, observers, events, options)
        let finish = a.download()
        return Task {
            a.loaded = try await finish()
            return a
        }
    }

    private init(_ env: DataEnvironment, _ observers: [AirObserver], _ events: [SolarEvent], _ options: Options) {
        self.env = env; self.observers = observers; self.events = events; self.options = options
        let latitude = observers[0].lat, longitude = observers[0].lon
        let now = env.now()
        fetchedAt = now
        model = OpenMeteoModels.choose(latitude, longitude)
        fbModel = OpenMeteoModels.fallbackModel != model ? OpenMeteoModels.fallbackModel : nil
        cells = options.shared ?? WeatherCells()
        // from yesterday's sunrise to the last day's sunset, by this place's own days (in America sunset is already the next UTC day)
        let today = OpenMeteoModels.dayAt(longitude, nowMs: now)
        let days = max(1, min(options.days ?? OpenMeteoModels.forecastDays(OpenMeteoModels.dayOfWeek(today)), Self.maxDays))
        self.days = days
        func edge(_ n: Int, _ event: SolarEvent) -> Double {
            let d = today.adding(days: n), t = OpenMeteoModels.eventTime(d, latitude, longitude, event)
            // no sunrise or sunset (polar day or night): the whole day
            return t.isFinite ? t : UTCCalendar.epochMs(d.year, d.month, d.day, 0) + (event == .sunrise ? 0 : Self.dayMs) - longitude / 15 * Self.hourMs
        }
        let t0 = edge(-1, .sunrise), t1 = edge(days - 1, .sunset)
        lastEvent = t1
        // the hours are read in pairs: one more after the last event
        window = (t0, min(t1 + Self.hourMs, now + Double(Self.maxDays - 1) * Self.dayMs))

        // two azimuths per event, at 1/4 and 3/4 of the window: every date is within ~2 deg of one
        var pts = observers.map { ($0.lat, $0.lon) }
        var distOf = observers.map { _ in 0.0 }
        var fans: [Fan] = []
        for (n, o) in observers.enumerated() {
            for event in events {
                let azimuths = [0.25, 0.75].map { OpenMeteoModels.eventAzimuth(o.lat, t0 + (t1 - t0) * $0, event) }
                // only the ones the observer's dates are read from
                let used = o.dates.map { dates in
                    Set(dates.map { Self.nearest(azimuths, OpenMeteoModels.eventAzimuth(o.lat, OpenMeteoModels.eventTime($0, o.lat, o.lon, event), event)) })
                }
                for (i, az) in azimuths.enumerated() where used?.contains(i) ?? true {
                    let idx = Self.distancesKm.map { d -> Int in
                        if d == 0 { return n }
                        pts.append(OpenMeteoModels.destination(o.lat, o.lon, az, d * 1000))
                        distOf.append(d)
                        return pts.count - 1
                    }
                    fans.append(Fan(observer: n, event: event, az: az, idx: idx))
                }
            }
        }
        self.pts = pts; self.distOf = distOf; self.fans = fans
        observerOn = Dictionary(observers.enumerated().flatMap { i, o in (o.dates ?? []).map { ($0, i) } }, uniquingKeysWith: { $1 })
    }

    /// Index of the azimuth nearest to `az`.
    private static func nearest(_ azimuths: [Double], _ az: Double) -> Int {
        var best = 0
        for i in azimuths.indices.dropFirst() where abs(azimuths[i] - az) < abs(azimuths[best] - az) { best = i }
        return best
    }

    // ── the download ──

    /// A problem the data are usable without.
    private final class Problem: @unchecked Sendable {
        private let lock = NSLock()
        private var error: Error?
        func note(_ e: Error) { lock.lock(); error = e; lock.unlock() }
        var last: Error? { lock.lock(); defer { lock.unlock() }; return error }
    }

    private func levels(_ m: String, _ high: Bool) -> [Int] {
        (m.hasPrefix("gem") || m.hasPrefix("cmc_gem") ? Self.gemLevelsMb : Self.defaultLevelsMb) + (high ? Self.highLevelsMb : [])
    }

    /// Reading an answer. The heights Open-Meteo gives are geopotential, in standard gravity: made geometric here, once per cell.
    private static func toSeries(_ json: JSONValue, _ levels: [Int] = [], latitudes: [Double] = []) throws -> [WeatherSeries] {
        try (json.array ?? [json]).enumerated().map { i, j in
            var cols: [String: [Double?]] = [:]
            for (k, v) in j["hourly"]?.object ?? [:] { cols[k] = v.numbers }
            let lat = j["latitude"]?.number, lon = j["longitude"]?.number
            if !levels.isEmpty {
                guard let at = lat ?? (i < latitudes.count ? latitudes[i] : nil), at.isFinite else { throw DataError.message("missing weather cell latitude") }
                let factor = G0 / gravityAtLatitude(at)
                for p in levels {
                    let name = "geopotential_height_\(p)hPa"
                    if let c = cols[name] { cols[name] = c.map { h in h.map { let x = $0 * factor; return x / (1 - x / GEOPOTENTIAL_R) } } }
                }
            }
            let has: (String) -> Bool = { (cols[$0] ?? []).contains { $0 != nil } }
            return WeatherSeries(times: (cols["time"] ?? []).map { $0 ?? .nan }, cols: cols, elevation: j["elevation"]?.number,
                                 levels: levels.filter { has("temperature_\($0)hPa") && has("geopotential_height_\($0)hPa") },
                                 cell: lat.flatMap { a in lon.map { [a, $0] } })
        }
    }

    private func heights(_ places: [(Double, Double)]) async throws -> [Double?] {
        try await env.groundHeights.at(places, env: env, retries: options.retries, timeout: options.timeout)
    }

    /// Asks one model for every point's cells (those not asked for yet); the answer by point once they are in.
    private func fetchModel(_ m: String, _ range: Range, high: Bool, ground: [Double?], _ problem: Problem) -> @Sendable () async throws -> [WeatherSeries] {
        let lv = levels(m, high)
        var hourly = ["temperature_2m", "surface_pressure"] + lv.map { "temperature_\($0)hPa" } + lv.map { "geopotential_height_\($0)hPa" }
        if options.humidity { hourly += ["dew_point_2m"] + lv.map { "relative_humidity_\($0)hPa" } }
        let query = "&hourly=\(hourly.joined(separator: ","))&start_date=\(UTCCalendar.dateString(epochMs: range.start))&end_date=\(UTCCalendar.dateString(epochMs: range.end))"
            + "&timeformat=unixtime&timezone=GMT&cell_selection=nearest" + (m == "best_match" ? "" : "&models=\(m)")
        let step = OpenMeteoModels.modelCellDeg(m, latitude, longitude, asFallback: m == fbModel)

        // the cells wanted, in order, and each point's mix of them
        var wanted: [String: Int] = [:]
        var asked: [(key: String, c: [String])] = []
        func ask(_ la: Double, _ lo: Double, _ height: String) -> Int {
            let lon = ((lo + 540).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
            let c = [jsFixed(max(-90, min(90, la)), 4), jsFixed(lon, 4), height]
            let k = "\(airVersion)|\(query)\(c.joined(separator: ","))"
            if let i = wanted[k] { return i }
            asked.append((k, c))
            wanted[k] = asked.count - 1
            return asked.count - 1
        }
        let distOf = self.distOf
        let mixes: [[(cell: Int, w: Double)]] = pts.enumerated().map { i, p in
            if distOf[i] == 0 {
                let h = observers[i].groundM ?? (i < ground.count ? ground[i] : nil)
                return [(ask(p.0, p.1, h.flatMap { $0.isFinite ? jsFixed($0, 1) : nil } ?? "nan"), 1)]
            }
            let y = p.0 / step, x = p.1 / step
            if distOf[i] >= Self.nearestKm || distOf[i] < Self.blendKm {
                return [(ask((y + 0.5).rounded(.down) * step, (x + 0.5).rounded(.down) * step, "nan"), 1)]
            }
            let j = y.rounded(.down), n = x.rounded(.down), v = y - j, u = x - n
            return [(j, n, (1 - v) * (1 - u)), (j, n + 1, (1 - v) * u), (j + 1, n, v * (1 - u)), (j + 1, n + 1, v * u)]
                .filter { $0.2 > 0 }.map { (ask($0.0 * step, $0.1 * step, "nan"), $0.2) }
        }
        let env = self.env, retries = options.retries, timeout = options.timeout
        let places = Dictionary(asked.map { ($0.key, $0.c) }, uniquingKeysWith: { a, _ in a })
        let answers = cells.get(asked.map { $0.key }, size: Self.maxCoords) { keys in
            let list = keys.map { places[$0]! }
            func column(_ n: Int) -> String { list.map { $0[n] }.joined(separator: ",") }
            let url = "\(Self.forecastURL)?latitude=\(column(0))&longitude=\(column(1))&elevation=\(column(2))\(query)"
            let lats = list.map { Double($0[0]) ?? .nan }
            return {
                let s = try Self.toSeries(try await env.openMeteoJSON(url, retries: retries, timeout: timeout), lv, latitudes: lats)
                if s.count != lats.count { throw DataError.message("Open-Meteo returned \(s.count) locations, expected \(lats.count)") }
                if s[0].times.isEmpty { throw DataError.message("Open-Meteo returned no hourly data for \(m)") }
                return s
            }
        }
        let own = asked.map { $0.c[2] != "nan" }
        return { [self] in
            var got: [WeatherSeries] = []
            for a in answers { got.append(try await a.answer.value[a.index]) }
            let lakes = await lakes(got, asWater: got.indices.filter { !own[$0] && got[$0].isWater && got[$0].cell != nil }, step, problem)
            return mixes.enumerated().map { i, mix in
                var s = Self.blend(mix.map { (lakes[$0.cell] ?? got[$0.cell], $0.w) })
                // the observer stands on land (and was asked for at the ground's height, which says nothing of the cell)
                s.waterShare = distOf[i] == 0 ? 0 : mix.allSatisfy { got[$0.cell].isWater } ? 1 : mix.reduce(0) { $0 + (got[$1.cell].isWater ? $1.w : 0) }
                return s
            }
        }
    }

    /// The water cells that are lakes, at their own height: Open-Meteo gives a lake the height 0 like the sea, with the levels above
    /// it at their real heights. The ground is 0 at a sea cell's middle, or somewhere in it; else its lowest is the lake's surface.
    private func lakes(_ got: [WeatherSeries], asWater water: [Int], _ step: Double, _ problem: Problem) async -> [Int: WeatherSeries] {
        var lakes: [Int: WeatherSeries] = [:]
        do {
            let middles = try await heights(water.map { (got[$0].cell![0], got[$0].cell![1]) })
            let inland = zip(water, middles).filter { ($0.1 ?? 0) != 0 }.map { $0.0 }
            let around = try await heights(inland.flatMap { i in Self.lakeSamples.map { (got[i].cell![0] + $0.0 * step, got[i].cell![1] + $0.1 * step) } })
            let n = Self.lakeSamples.count
            for (k, i) in inland.enumerated() {
                let here = around[k * n..<(k + 1) * n].compactMap { $0 }
                if let lowest = here.min(), !here.contains(0) { lakes[i] = Self.atHeight(got[i], lowest) }
            }
        } catch { problem.note(error) }
        return lakes
    }

    /// A cell given at sea level, its lowest air moved to `height`: the temperature kept, the pressure that of its own column there (its
    /// logarithm straight between the levels; below the sea, by the weight of air as warm as the lowest).
    private static func atHeight(_ s: WeatherSeries, _ height: Double) -> WeatherSeries {
        let t2 = s.cols["temperature_2m"] ?? []
        let columns = s.levels.sorted(by: >).map { (Double($0), s.cols["geopotential_height_\($0)hPa"] ?? []) }
        let pressure = (s.cols["surface_pressure"] ?? []).enumerated().map { hour, p0 -> Double? in
            guard let p0 = p0, hour < t2.count, let t = t2[hour] else { return nil }
            if height < 0 { return p0 * exp(-G0 * height / (rDry * (t + celsiusZeroK))) }
            var below = (h: 0.0, p: p0), before = below, found = false
            for (p, column) in columns {
                guard hour < column.count, let h = column[hour], p < below.p, h > below.h else { continue }
                before = below; below = (h, p); found = true
                if h >= height { break }
            }
            if !found { return nil } // no level to go by
            return before.p * pow(below.p / before.p, (height - before.h) / (below.h - before.h))
        }
        var out = s
        out.elevation = height
        out.cols["surface_pressure"] = pressure
        return out
    }

    /// One series from several cells', each column the weighted mean (missing where any cell lacks it). Weights sum to 1.
    private static func blend(_ mix: [(s: WeatherSeries, w: Double)]) -> WeatherSeries {
        let first = mix[0].s
        if mix.count == 1 { return first }
        var cols: [String: [Double?]] = ["time": first.cols["time"] ?? []]
        for name in first.cols.keys where name != "time" {
            let columns = mix.map { ($0.s.cols[name] ?? [], $0.w) }
            cols[name] = first.times.indices.map { h in
                var sum = 0.0
                for (c, w) in columns {
                    guard h < c.count, let v = c[h] else { return nil }
                    sum += w * v
                }
                return sum
            }
        }
        return WeatherSeries(times: first.times, cols: cols, elevation: mix.reduce(0) { $0 + $1.w * ($1.s.elevation ?? .nan) },
                             levels: first.levels.filter { p in mix.allSatisfy { $0.s.levels.contains(p) } }, cell: first.cell)
    }

    /// Sea-surface temperature by point.
    private func fetchMarine(_ idx: [Int]) async throws -> [Int: WeatherSeries] {
        var out: [Int: WeatherSeries] = [:]
        try await withThrowingTaskGroup(of: [(Int, WeatherSeries)].self) { g in
            for list in idx.chunked(Self.maxCoords) {
                g.addTask { [self] in
                    let url = "\(Self.marineURL)?latitude=\(list.map { jsFixed(pts[$0].0, 4) }.joined(separator: ","))"
                        + "&longitude=\(list.map { jsFixed(pts[$0].1, 4) }.joined(separator: ","))"
                        + "&hourly=sea_surface_temperature&past_days=1&forecast_days=\(min(days, 8))&timeformat=unixtime&timezone=GMT"
                    let ms = try Self.toSeries(try await env.openMeteoJSON(url, retries: options.retries, timeout: options.timeout))
                    return zip(list, ms).filter { !$0.1.times.isEmpty && ($0.1.cols["sea_surface_temperature"] ?? []).contains { $0 != nil } }
                }
            }
            for try await part in g { for (i, s) in part { out[i] = s } }
        }
        return out
    }

    /// Begins the download; the closure waits for it.
    private func download() -> @Sendable () async throws -> Loaded {
        let now = fetchedAt, window = self.window, problem = Problem()
        // the ground's height at each point: which are open water, and an observer's own where it isn't given
        let grounds = Task { () -> [Double?] in
            do { return try await heights(pts) } catch { problem.note(error); return [] } // the cells' own heights stand in
        }
        // The fallback only where the chosen model may have ended: from a day before its least reach on, if the window goes that far
        let reach = Self.reachHours[model]
        let fbStart = reach.map { now + ($0 - 24) * Self.hourMs } ?? window.start
        let fbRange: Range? = fbModel != nil && fbStart < window.end ? (fbStart, window.end) : nil
        typealias Load = @Sendable () async throws -> [WeatherSeries]
        let first: @Sendable ([Double?]) -> (Load, Load?) = { [self] ground in
            (fetchModel(model, window, high: false, ground: ground, problem),
             fbModel.flatMap { m in fbRange.map { fetchModel(m, $0, high: false, ground: ground, problem) } })
        }
        // the forecast is asked for at the observers' heights: only those not given must be known first
        let begun = observers.allSatisfy { $0.groundM?.isFinite ?? false } ? first([]) : nil
        return { [self] in
            let (loadFc, loadFb): (Load, Load?)
            if let b = begun { (loadFc, loadFb) = b } else { (loadFc, loadFb) = first(await grounds.value) }
            async let ra = settled { try await loadFc() }
            async let rb = settled { try await loadFb?() ?? [] }
            async let rc = settled { () -> [Int: WeatherSeries]? in
                let sea = Self.sea(await grounds.value)
                return self.options.seaSurfaceTemperature && !sea.isEmpty ? try await self.fetchMarine(sea) : nil
            }
            let (a, b, c) = await (ra, rb, rc)
            let ground = await grounds.value
            if case .failure(let e) = a, fbModel == nil || b.failed != nil { throw e }
            var fc = a.value ?? [], fb = b.value ?? []
            var fbAsked = fbRange
            if let e = a.failed ?? b.failed { problem.note(e) }
            // the chosen model failed, or ended before the fallback's days (or the window's end): the fallback's whole range after all
            if let m = fbModel, reach != nil, fc.isEmpty || (fc[0].times.last ?? .nan) * 1000 < min(fbStart, lastEvent) {
                do {
                    fb = try await fetchModel(m, window, high: false, ground: ground, problem)()
                    fbAsked = window
                } catch {
                    problem.note(error)
                    if fc.isEmpty { throw error }
                }
            }
            // high ground: the same requests again with the levels above 700 mb. Should that fail, the columns without them stay: the
            // events on that ground are refused as before
            if (fc + fb).contains(where: { ($0.elevation ?? -.infinity) > Self.highGroundM }) {
                let againFc: Load? = fc.isEmpty ? nil : fetchModel(model, window, high: true, ground: ground, problem)
                let againFb: Load? = fb.isEmpty ? nil : fbModel.flatMap { m in fbAsked.map { fetchModel(m, $0, high: true, ground: ground, problem) } }
                async let ra2 = settled { try await againFc?() }
                async let rb2 = settled { try await againFb?() }
                let (a2, b2) = await (ra2, rb2)
                if let e = a2.failed { problem.note(e) } else if let v = a2.value ?? nil { fc = v }
                if let e = b2.failed { problem.note(e) } else if let v = b2.value ?? nil { fb = v }
            }
            let any = fc.isEmpty ? fb : fc
            // open water: where our terrain puts the point at sea level (without it: where all its cells are)
            let water = Self.sea(ground.isEmpty ? any.map { $0.elevation } : ground)
            var marine: [Int: WeatherSeries] = [:]
            if options.seaSurfaceTemperature && !water.isEmpty {
                do {
                    if let e = c.failed { throw e }
                    if let m = c.value ?? nil { marine = m } else { marine = try await fetchMarine(water) }
                } catch { problem.note(error) } // keep going without water temperatures
            }
            let ends = [fc, fb].filter { !$0.isEmpty }.map { $0[0].times }
            return Loaded(fc: fc, fb: fb, marine: marine, water: Set(water), stamp: ends.map { $0.first!.compactString }.joined(separator: "."),
                          coverage: (ends.map { $0.first! }.min()! * 1000, ends.map { $0.last! }.max()! * 1000), problem: problem.last, cell: any[0].cell)
        }
    }

    private static func sea(_ heights: [Double?]) -> [Int] { heights.indices.filter { heights[$0] == 0 } }

    // ── reading it ──

    /// value of an hourly column at time t (epoch ms), linear; NaN outside or at gaps
    private static func at(_ s: WeatherSeries, _ name: String, _ t: Double) -> Double {
        guard let col = s.cols[name], !s.times.isEmpty else { return .nan }
        let x = (t / 1000 - s.times[0]) / 3600
        if !(x >= 0 && x <= Double(s.times.count - 1)) { return .nan }
        let i = min(Int(x.rounded(.down)), s.times.count - 2), f = x - Double(i)
        let a = i >= 0 && i < col.count ? col[i] : nil, b = i + 1 < col.count ? col[i + 1] : nil
        guard let av = a, let bv = b else { return f < 0.5 ? (a ?? .nan) : (b ?? .nan) }
        return av + (bv - av) * f
    }

    /// Water temperature at time t: the marine forecast, held at its last value beyond its 8 days.
    private static func sst(_ s: WeatherSeries, _ t: Double) -> Double {
        let v = at(s, "sea_surface_temperature", t)
        if v.isFinite { return v }
        let col = s.cols["sea_surface_temperature"] ?? []
        for i in col.indices.reversed() { if let c = col[i], t > s.times[i] * 1000 { return c } }
        return .nan
    }

    /// Profile at a point from one series, or nil if anything it should have is missing at time t, so that the whole path is taken from
    /// the other model.
    private func profile(_ s: WeatherSeries, _ i: Int, _ t: Double, _ distanceKm: Double) -> PathProfile? {
        let t2 = Self.at(s, "temperature_2m", t), ps = Self.at(s, "surface_pressure", t)
        guard t2.isFinite, ps.isFinite, let elev = s.elevation, elev.isFinite else { return nil }
        let h0 = elev + Self.sensorM
        // Pressure must fall from the sensor, even if a higher model level clears the height cutoff.
        let sensorP = ps * exp(-G0 * Self.sensorM / (Self.rDry * (t2 + Self.celsiusZeroK)))
        var lv = [ProfileLevel(h: h0, t: t2, p: sensorP)]
        // humidity is optional: a missing value never rejects the profile (the calculator fills it in)
        if options.humidity { let td = Self.at(s, "dew_point_2m", t); if td.isFinite { lv[0].td = td } }
        for p in s.levels where Double(p) < sensorP {
            let z = Self.at(s, "geopotential_height_\(p)hPa", t), tp = Self.at(s, "temperature_\(p)hPa", t)
            guard z.isFinite, tp.isFinite else { return nil }
            if z > h0 + 1 {
                var l = ProfileLevel(h: z, t: tp, p: Double(p))
                if options.humidity { let rh = Self.at(s, "relative_humidity_\(p)hPa", t); if rh.isFinite { l.rh = rh } }
                lv.append(l)
            }
        }
        var prof = PathProfile(distanceKm: distanceKm, levels: lv)
        if loaded.water.contains(i) {
            prof.water = true
            let sst = loaded.marine[i].map { Self.sst($0, t) } ?? .nan
            if sst.isFinite { prof.skinC = sst }
        }
        return prof
    }

    private func air(_ observer: Int, _ date: PlainDate, _ event: SolarEvent) -> AtmosphereSpec? {
        let lat = observers[observer].lat, lon = observers[observer].lon
        let k = "\(date.year)-\(date.month)-\(date.day)|\(event.rawValue)"
        // the place too: netz's air and the person's own are of the same day
        let id = "\(k)|@\(jsFixed(lat, 5)),\(jsFixed(lon, 5))"
        lock.lock(); defer { lock.unlock() }
        if let hit = built[id] { return hit }
        var res: AtmosphereSpec? = nil
        let t = OpenMeteoModels.eventTime(date, lat, lon, event)
        let mine = fans.filter { $0.observer == observer && $0.event == event }
        if t.isFinite, t >= loaded.coverage.start, t <= loaded.coverage.end, !mine.isEmpty {
            let fan = mine[Self.nearest(mine.map { $0.az }, OpenMeteoModels.eventAzimuth(lat, t, event))]
            // the whole path from one model: the chosen one if it is complete and real air, else the fallback's
            for (series, name) in [(loaded.fc, model), (loaded.fb, fbModel ?? "")] where !series.isEmpty {
                let path = zip(fan.idx, Self.distancesKm).compactMap { profile(series[$0], $0, t, $1) }
                guard path.count == fan.idx.count else { continue }
                let fitted = options.sunsetAirCorrection
                    ? OpenMeteoModels.sunsetAirModel(name, event: event, lat: lat, lon: lon, t: t, fetchedAt: fetchedAt) : nil
                let final = fitted.map { DataSunsetAir.correctPath(path, $0, waterShares: fan.idx.map { series[$0].waterShare }) } ?? path
                if DataGuard.pathProblem(final) != nil { continue }
                res = AtmosphereSpec(path: final, key: "om|\(name)|v\(airVersion)|\(loaded.stamp)|\(id)\(options.humidity ? "|h" : "")\(fitted.map { "|air-\($0)1" } ?? "")")
                usedModel[k] = name
                break
            }
        }
        built[id] = .some(res)
        return res
    }

    /// The air at the (first) observer's sunrises and sunsets.
    func spec(_ date: PlainDate, _ event: SolarEvent) -> AtmosphereSpec? { events.contains(event) ? air(0, date, event) : nil }

    /// The air at a day's (first) event from that day's own vantage point; nil on a day none was given for.
    func ofDay(_ date: PlainDate) -> AtmosphereSpec? { observerOn[date].flatMap { air($0, date, events[0]) } }

    func modelOf(_ date: PlainDate, _ event: SolarEvent) -> String? {
        lock.lock(); defer { lock.unlock() }
        return usedModel["\(date.year)-\(date.month)-\(date.day)|\(event.rawValue)"]
    }

    var provider: AtmosphereProvider { ClosureAtmosphereProvider { [self] d, e, _ in spec(d, e) } }
}

/// `Promise.allSettled` of one.
func settled<T: Sendable>(_ f: @Sendable () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await f()) } catch { return .failure(error) }
}

extension Result {
    var value: Success? { if case .success(let v) = self { return v }; return nil }
    var failed: Failure? { if case .failure(let e) = self { return e }; return nil }
}
