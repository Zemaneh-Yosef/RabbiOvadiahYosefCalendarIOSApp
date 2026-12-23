import Foundation

/// What a load gives the calculator (refraction-data.js RefractionData), plus what the screens show.
public struct RefractionData: @unchecked Sendable {
    /// forecast -> the server's climatology -> monthly normals -> nil. nil when the weather switch is off (standard air).
    public var provider: AtmosphereProvider?
    /// The terrain horizon set for visible sunrise and the base level (nil if unavailable or not asked for).
    public var horizon: HorizonSet?
    /// What else the server sent with the set (its area, terrain, ...), without the points' profiles.
    public var horizonJSON: JSONValue?
    public var normals: WeatherNormals?
    /// When the forecast behind `provider` was downloaded (epoch ms); nil = no forecast.
    public var forecastFetchedAt: Double?
    /// true = no forecast request was made.
    public var fromCache: Bool
    /// Evening haze + light pollution for nightfall by the stars; nil when it could not be had or the haze switch is off.
    public var haze: HazeData?
    /// What could not be loaded, for logging.
    public var notes: [String]
    /// The server is still computing this place's first horizon: ask again in this many seconds.
    public var horizonRetryS: Double?
    /// When the next model run (forecast or haze) is due (epoch ms); nil = unknown.
    public var nextCheckAt: Double?
    /// Open-Meteo answered "too many requests": ask again after this (epoch ms).
    public var retryAt: Double?
    /// Where each kind came from.
    public var sources: RefractionStatus.Sources

    /// When to look for newer data (`refractionRecheckMs`), ms from `now`.
    public func recheckMs(now: Double) -> Double {
        var waits: [Double] = []
        if let r = retryAt, r != 0 { waits.append(r - now) }
        if let h = horizonRetryS, h != 0 { waits.append(h * 1000) }
        if let m = waits.min() { return max(RefractionLoader.minRecheckMs, m) }
        if let n = nextCheckAt, n != 0 { return max(RefractionLoader.minRecheckMs, n - now) }
        let staleIn = forecastFetchedAt.map { $0 + RefractionLoader.forecastTtlMs - now } ?? RefractionLoader.forecastTtlMs
        return max(RefractionLoader.minRecheckMs, staleIn)
    }
}

/// What is stored for a place (readCachedRefraction): enough to draw before anything is fetched.
public struct CachedRefraction: Sendable {
    public var horizon: HorizonSet?
    public var horizonJSON: JSONValue?
    public var normals: WeatherNormals?
    public var forecast: StoredForecast?
    public var haze: HazeData?
    public var terrainCheckedAt: Double?

    /// The best provider available without network: the stored forecast (then the normals), else the normals alone.
    public var provider: AtmosphereProvider? {
        if let f = forecast { return RefractionLoader.providerFromSnapshot(f.table, normals) }
        return normals.flatMap { DataProviders.monthlyClimate($0.climate) }
    }
}

/// A stored forecast: the provider's results for yesterday .. +33 days, stamped with when it was fetched.
public struct StoredForecast: Codable, Sendable {
    public var fetchedAt: Double
    public var table: ProviderSnapshot
    /// The centre of the weather model's cell Open-Meteo answered from (nil: its source reported none).
    public var cell: [Double]?
}

/// Loads a place's weather, terrain and haze data (refraction-data.js loadRefraction): from storage when current,
/// else the network, into the values the calculator is built with. Never throws for network failures: missing
/// pieces come back nil and are listed in `notes`.
public final class RefractionLoader: @unchecked Sendable {
    /// A forecast younger than this is used as-is when Open-Meteo's record of the models' runs can't be read.
    public static let forecastTtlMs = 3.0 * 60 * 60 * 1000
    /// Older than the TTL but younger than this: shown at once while a fresh forecast loads.
    public static let forecastMaxAgeMs = 48.0 * 60 * 60 * 1000
    static let forecastDays = 33
    /// Days, from today, that the day's own weather reaches (Open-Meteo's forecast).
    public static let forecastReachDays = 16
    public static let hazeTtlMs = 6.0 * 60 * 60 * 1000
    static let hazeCalibrationMaxAgeMs = 30.0 * 24 * 60 * 60 * 1000
    static let hazeNormalsMaxAgeMs = 365.0 * 24 * 60 * 60 * 1000
    static let terrainCheckMs = 24.0 * 60 * 60 * 1000

    /// The server answered with a horizon that can't be this location's terrain (guardHorizon).
    struct HorizonRefusedError: Error, LocalizedError { var errorDescription: String? { "refused (not this place's terrain)" } }

    /// Whether a failed request to the refraction server still got an answer from it (it can be reached).
    static func serverAnswered(_ e: Error) -> Bool {
        switch e {
        case is HorizonPendingError, is HorizonRefusedError: return true
        case let h as ServerHTTPError: return (200..<500).contains(h.status)
        default: return false
        }
    }
    static let climateMaxAgeMs = 90.0 * 24 * 60 * 60 * 1000
    public static let minRecheckMs = 60.0 * 1000

    /// The loader's inputs: the three user switches and the site's options.
    public struct Options: Sendable {
        /// Weather (refraction data): forecasts, normals, the server's profiles. Off: none fetched, standard air.
        public var weather = true
        /// Terrain: the server's horizon set (visible sunrise / base level). Off: never fetched.
        public var terrain = true
        /// Haze for nightfall by the stars (CAMS / GEFS, AERONET calibration, light pollution). Off: never fetched.
        public var haze = true
        /// Also fetch dew points / relative humidity.
        public var humidity = false
        /// Also fetch sea-surface temperatures.
        public var seaSurface = false
        /// The horizon must include the composite moonrise / moonset horizon.
        public var moon = false
        /// Typical air only (a print past the forecast).
        public var typical = false
        /// The elevation the calendar uses there: with it, the place's own base level is loaded too (`OwnBases`).
        public var heightM: Double? = nil
        /// Ignore the stored forecast and fetch.
        public var force = false
        /// Also load the server's climatology for this range (e.g. a yearly print).
        public var prefetch: (from: PlainDate, days: Int)? = nil
        public init(weather: Bool = true, terrain: Bool = true, haze: Bool = true, humidity: Bool = false, seaSurface: Bool = false,
                    moon: Bool = false, typical: Bool = false, force: Bool = false, prefetch: (from: PlainDate, days: Int)? = nil) {
            self.weather = weather; self.terrain = terrain; self.haze = haze; self.humidity = humidity; self.seaSurface = seaSurface
            self.moon = moon; self.typical = typical; self.force = force; self.prefetch = prefetch
        }
    }

    public let env: DataEnvironment
    public let status: RefractionStatus
    let store: RefractionStore
    let ownBases: OwnBases

    public init(environment: DataEnvironment = DataEnvironment(), cache: RefractionCache, status: RefractionStatus = .shared) {
        env = environment
        self.status = status
        store = RefractionStore(cache: cache)
        ownBases = OwnBases(environment: environment, cache: cache)
    }

    // ── snapshots ──

    static func snapshotKey(_ d: PlainDate, _ e: SolarEvent) -> String { "\(d)|\(e.rawValue)" }

    /// Evaluate a provider for every sunrise / sunset in a range and keep the plain results (`snapshotProvider`).
    public static func snapshot(_ provider: AtmosphereProvider, from: PlainDate, days: Int, place: ProviderPlace? = nil) -> ProviderSnapshot {
        var table: ProviderSnapshot = [:]
        for i in 0..<days {
            let date = from.adding(days: i)
            for ev in [SolarEvent.sunrise, .sunset] {
                if let s = provider.atmosphere(on: date, event: ev, at: place) { table[snapshotKey(date, ev)] = s }
            }
        }
        return table
    }

    /// A provider from a snapshot, falling back to the normals for dates outside it.
    public static func providerFromSnapshot(_ table: ProviderSnapshot, _ normals: WeatherNormals?) -> AtmosphereProvider {
        DataProviders.chain([SnapshotAtmosphereProvider(table), normals.flatMap { DataProviders.monthlyClimate($0.climate) }])
    }

    /// Yesterday at this longitude (the forecast and server ranges start yesterday).
    public func yesterday(at lon: Double) -> PlainDate {
        let ms = (env.now() + lon / 15 * 3_600_000).rounded()
        return PlainDate(epochDay: Int((ms / 86_400_000).rounded(.down))).adding(days: -1)
    }

    /// Yesterday's air from the forecast stored before (nil: none): a new forecast begins with today (`OpenMeteoModels.pastDays`),
    /// and yesterday's times (last night's, a day swiped back, the watch's) keep the forecast they had.
    func yesterdayFrom(_ stored: StoredForecast?, at lon: Double, humidity: Bool) -> AtmosphereProvider? {
        guard let table = stored?.table, Self.snapshotHasHumidity(table) == humidity else { return nil }
        var kept: ProviderSnapshot = [:]
        for ev in [SolarEvent.sunrise, .sunset] {
            let k = Self.snapshotKey(yesterday(at: lon), ev)
            // the paths' air names its source in its key only
            if let s = table[k], s.path != nil ? !(s.key ?? "").hasPrefix("srv|climatology") : s.source == "forecast" { kept[k] = s }
        }
        return kept.isEmpty ? nil : SnapshotAtmosphereProvider(kept)
    }

    /// The last day the weather forecast reaches at this longitude.
    public func lastForecastDay(at lon: Double) -> PlainDate { yesterday(at: lon).adding(days: Self.forecastReachDays) }

    // ── reading what is stored ──

    struct Stored {
        var places: RefractionStore.Places
        var cached: CachedRefraction?
        var skyBlp: Double?
        var hasSky: Bool
    }

    struct StoredHaze: Codable {
        var normals: HazeSeries
        var normalsRange: [String]
        var source: String
        var normalsFetchedAt: Double?
        var forecast: HazeSeries?
        var forecastFetchedAt: Double?
        var forecastSource: String?
        var aodScale: Double?
        var calibratedAt: Double?
    }

    func guardHorizon(_ h: StoredHorizonSet?, _ lat: Double, _ lon: Double) -> StoredHorizonSet? {
        h.flatMap { AtmosphereGuard.horizonProblem($0.set, lat, lon) == nil ? $0 : nil }
    }

    func hazeFromStored(_ st: StoredHaze?, blp: Double?) -> HazeData? {
        guard let st = st, !st.normals.aod.isEmpty else { return nil }
        let fresh = st.forecastFetchedAt.map { env.now() - $0 < Self.forecastMaxAgeMs } ?? false
        return HazeData(normals: st.normals, forecast: fresh ? st.forecast : nil, blpCdM2: blp,
                        forecastFetchedAt: fresh ? st.forecastFetchedAt : nil, normalsRange: st.normalsRange, source: st.source,
                        forecastSource: fresh ? st.forecastSource : nil, aodScale: st.aodScale.flatMap { $0.isFinite ? $0 : nil })
    }

    func readStored(_ lat: Double, _ lon: Double) -> Stored {
        let places = store.placesFor(lat, lon)
        let stat = store.readHorizon(places.horizon.id)
        var forecast = store.readDecoded(RefractionStore.key(.forecast, places.forecast.id), StoredForecast.self)
        let storedNormals = store.readJSON(RefractionStore.key(.normals, places.normals.id))?["normals"]
        let storedHaze = store.readDecoded(RefractionStore.key(.haze, places.haze.id), StoredHaze.self)
        let sky = store.readJSON(RefractionStore.key(.sky, places.sky.id))
        if let f = forecast, env.now() - f.fetchedAt > Self.forecastMaxAgeMs { forecast = nil }
        let skyBlp = sky?["blpCdM2"]?.number
        let haze = hazeFromStored(storedHaze, blp: skyBlp)
        let normals = storedNormals.flatMap { try? $0.decode(WeatherNormals.self) }
        if stat == nil && forecast == nil && haze == nil && normals == nil { return Stored(places: places, cached: nil, skyBlp: skyBlp, hasSky: sky != nil) }
        let h = guardHorizon(stat?.horizon, lat, lon)
        if h != nil, let stat = stat, stat.jsonSize != nil {
            DispatchQueue.global(qos: .utility).async { [store] in store.packHorizon(places.horizon.id, stat) }
        }
        return Stored(places: places, cached: CachedRefraction(horizon: h?.set, horizonJSON: h?.header, normals: normals, forecast: forecast, haze: haze,
                                                              terrainCheckedAt: stat?.checkedAt), skyBlp: skyBlp, hasSky: sky != nil)
    }

    /// What previous loads stored for this spot: render with it before anything is fetched.
    public func readCached(_ lat: Double, _ lon: Double) -> CachedRefraction? { readStored(lat, lon).cached }

    // ── climate envelope ──

    func loadClimateEnvelope(_ lat: Double, _ lon: Double) async -> String? {
        let key = RefractionStore.climateKey(ClimateEnvelopeStore.cellId(lat, lon))
        if let st = store.readJSON(key), ClimateEnvelopeStore.isEnvelope(st["envelope"]), let e = try? st["envelope"]!.decode(ClimateEnvelope.self) {
            ClimateEnvelopeStore.shared.set(e)
            if env.now() - (st["fetchedAt"]?.number ?? 0) < Self.climateMaxAgeMs { return nil }
        }
        do {
            guard let (e, raw) = try await ServerClients.climateEnvelope(env, lat: lat, lon: lon) else { return nil }
            ClimateEnvelopeStore.shared.set(e)
            store.writeReference(key, JSONValue.object(["fetchedAt": .number(env.now()), "envelope": raw]).data())
            return nil
        } catch { return "climate envelope: \(messageOf(error))" }
    }

    // ── haze ──

    final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var list: [String] = []
        func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
        func add(_ what: String, _ e: Error) { add("\(what): \(messageOf(e))") }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    struct HazeOutcome { var haze: HazeData?; var nextCheckAt = Double.infinity; var forecastSource: String?; var lightPollution = false }

    func loadHaze(_ lat: Double, _ lon: Double, notes: Notes, force: Bool, reference: Bool,
                  sky: RefractionStore.Spot?, storedBlp: Double?) async -> HazeOutcome {
        var outcome = HazeOutcome()
        let here = RefractionStore.spot(lat, lon)
        let key = reference ? RefractionStore.referenceHazeKey(here.id) : RefractionStore.key(.haze, here.id)
        let st = store.readDecoded(key, StoredHaze.self)
        let skySpot = reference ? nil : (sky ?? here)
        let now = env.now()
        let normalsOk = st.map { !$0.normals.aod.isEmpty && now - ($0.normalsFetchedAt ?? 0) < Self.hazeNormalsMaxAgeMs } ?? false
        var runs: ModelRuns.State? = nil
        if !reference, let st = st, let fAt = st.forecastFetchedAt {
            runs = st.forecastSource == "gefs" ? ModelRuns.State(current: now - fAt < Self.hazeTtlMs, nextCheckAt: fAt + Self.hazeTtlMs)
                : await env.runState(ModelRuns.hazeDomains(lat, lon), fetchedAt: fAt, fallbackTtlMs: Self.hazeTtlMs)
        }
        let forecastOk = reference || (!force && runs?.current == true && st != nil)
        let calibrationOk = st?.calibratedAt.map { now - $0 < Self.hazeCalibrationMaxAgeMs } ?? false
        let env = self.env
        async let normalsR: HazeClient.Normals? = normalsOk ? nil : {
            do { return try await HazeClient.normals(env, lat, lon) } catch { notes.add("haze normals", error); return nil }
        }()
        async let fcR: (HazeSeries, String)? = forecastOk ? nil : {
            do { return (try await HazeClient.forecast(env, lat, lon), "cams") } catch {
                notes.add("haze forecast (Open-Meteo)", error)
                do { return (try await HazeClient.gefsForecast(env, lat, lon), "gefs") } catch {
                    notes.add("haze forecast (NOAA GEFS-Aerosols)", error); return nil
                }
            }
        }()
        async let lpR: JSONValue? = skySpot == nil || storedBlp != nil ? nil : {
            do { return try await LightPollutionClient.fetch(env, lat: skySpot!.lat, lon: skySpot!.lon) } catch { notes.add("light pollution", error); return nil }
        }()
        async let scaleR: Double? = calibrationOk ? nil : {
            do { return try await ServerClients.hazeCalibration(env, lat: lat, lon: lon) } catch { notes.add("haze calibration", error); return nil }
        }()
        let (normals, fc, lp, scale) = await (normalsR, fcR, lpR, scaleR)
        let blp = lp?["blpCdM2"]?.number
        if let skySpot = skySpot, let blp = blp {
            let px = lp?["pixel"]
            var pixel: JSONValue
            if let r = px?["row"]?.number, let c = px?["col"]?.number, r == r.rounded(), c == c.rounded() {
                pixel = .object(["row": .number(r), "col": .number(c)])
            } else {
                let p = RefractionStore.skyPixel(skySpot.lat, skySpot.lon)
                pixel = .object(["row": .number(p.row), "col": .number(p.col)])
            }
            store.writeForPlace(skySpot, .sky, JSONValue.object(["blpCdM2": .number(blp), "pixel": pixel]).data(), cell: .set(pixel))
        }
        outcome.lightPollution = (blp ?? storedBlp) != nil
        let baseNormals: (HazeSeries, [String], String)?
        if let n = normals { baseNormals = (n.series, n.range, n.source) }
        else if let st = st, !st.normals.aod.isEmpty { baseNormals = (st.normals, st.normalsRange, st.source) }
        else { baseNormals = nil }
        guard let base = baseNormals else { return outcome }
        let out = StoredHaze(normals: base.0, normalsRange: base.1, source: base.2,
                             normalsFetchedAt: normals != nil ? now : st?.normalsFetchedAt,
                             forecast: fc?.0 ?? st?.forecast, forecastFetchedAt: fc != nil ? now : st?.forecastFetchedAt,
                             forecastSource: fc?.1 ?? st?.forecastSource, aodScale: scale ?? st?.aodScale,
                             calibratedAt: scale != nil ? now : st?.calibratedAt)
        if !reference {
            var next: ModelRuns.State? = nil
            if let fc = fc {
                next = fc.1 == "gefs" ? ModelRuns.State(current: true, nextCheckAt: now + Self.hazeTtlMs)
                    : await env.runState(ModelRuns.hazeDomains(lat, lon), fetchedAt: now, fallbackTtlMs: Self.hazeTtlMs)
            } else if forecastOk { next = runs }
            if let n = next { outcome.nextCheckAt = n.nextCheckAt }
        }
        if normals != nil || fc != nil || scale != nil {
            if let data = try? JSONEncoder().encode(out) {
                if !reference {
                    store.writeForPlace(here, .haze, data, cell: normals?.cell.map { .set(.array($0.map { .number($0) })) } ?? .keep)
                } else { store.writeReference(key, data) }
            }
        }
        let h = hazeFromStored(out, blp: blp ?? storedBlp)
        outcome.haze = h
        outcome.forecastSource = h?.forecast != nil ? (h?.forecastSource ?? "cams") : nil
        return outcome
    }

    /// The average haze of a reference place (normals and calibration; no forecast), stored apart from the user's places.
    public func loadReferenceHaze(_ lat: Double, _ lon: Double) async -> HazeData? {
        await loadHaze(lat, lon, notes: Notes(), force: false, reference: true, sky: nil, storedBlp: nil).haze
    }

    public func readCachedReferenceHaze(_ lat: Double, _ lon: Double) -> HazeData? {
        hazeFromStored(store.readDecoded(RefractionStore.referenceHazeKey(RefractionStore.placeId(lat, lon)), StoredHaze.self), blp: nil)
    }

    // ── loading ──

    /// Load everything for one spot (`loadRefraction`).
    public func load(_ lat: Double, _ lon: Double, options: Options = Options()) async -> RefractionData {
        var kinds: Set<RefractionStatus.Kind> = []
        if options.weather { kinds.insert(.weather) }
        if options.terrain { kinds.insert(.terrain) }
        if options.haze { kinds.insert(.haze) }
        status.started(lat, lon, kinds)
        var schedule = Double.infinity
        async let envelopeNote: String? = options.weather ? loadClimateEnvelope(lat, lon) : nil
        var data = await loadNow(lat, lon, options, &schedule)
        if let n = await envelopeNote { data.notes.append(n) }
        if let f = data.forecastFetchedAt {
            let runs = await env.runState(ModelRuns.forecastDomains(lat, lon), fetchedAt: f, fallbackTtlMs: Self.forecastTtlMs)
            schedule = min(schedule, runs.nextCheckAt)
        }
        data.nextCheckAt = schedule.isFinite ? schedule : nil
        let blocked = await env.openMeteoBlockedUntil()
        data.retryAt = blocked > 0 ? blocked : nil
        let failed = options.weather && data.provider == nil || options.terrain && data.horizon == nil && data.horizonRetryS == nil
            && data.notes.contains { $0.hasPrefix("horizon:") }
        status.finished(lat, lon, failedAt: failed ? env.now() : nil, waitingForHorizon: data.horizonRetryS != nil, sources: data.sources, notes: data.notes)
        return data
    }

    private func loadNow(_ lat: Double, _ lon: Double, _ options: Options, _ schedule: inout Double) async -> RefractionData {
        let stored = readStored(lat, lon)
        let p = stored.places, cached = stored.cached
        var seen = Set<String>()
        store.inUse = p.all.map { $0.id }.filter { seen.insert($0).inserted }
        let notes = Notes()
        var sources = RefractionStatus.Sources()
        let env = self.env

        // ── haze (alongside the rest) ──
        let skyBlp = stored.skyBlp
        let hazeTask = Task { () -> HazeOutcome in
            options.haze ? await self.loadHaze(p.haze.lat, p.haze.lon, notes: notes, force: options.force, reference: false, sky: p.sky, storedBlp: skyBlp)
                : HazeOutcome()
        }

        // ── the horizon: the stored one, checked about once a day against the server's terrain ──
        let cachedHorizon = cached.flatMap { c in c.horizonJSON.flatMap { j in c.horizon.map { StoredHorizonSet(header: j, set: $0) } } }
        let storedSet = !options.moon || cachedHorizon?.set.moon != nil ? cachedHorizon : nil
        let checkedBefore = cached?.terrainCheckedAt
        /// The horizon to use, the server's answer when it was downloaded, when the terrain was checked, and when to ask again.
        typealias HorizonOutcome = (horizon: StoredHorizonSet?, answer: Data?, checkedAt: Double?, retryS: Double?)
        let horizonTask = Task { () -> HorizonOutcome in
            let outcome = await loadHorizon()
            // with the horizon, so that the first times shown are already the person's own
            if let h = options.heightM, let set = outcome.horizon?.set, let problem = await self.ownBases.load(lat, lon, heightM: h, set: set, announce: false) {
                notes.add(problem)
            }
            return outcome
        }
        @Sendable func loadHorizon() async -> HorizonOutcome {
            if !options.terrain { return (nil, nil, nil, nil) }
            var checkedAt = checkedBefore
            func fetchHorizon(_ version: String) async throws -> HorizonOutcome {
                let h = try await HorizonClient.fetchHorizonForArea(env, lat: p.horizon.lat, lon: p.horizon.lon,
                                                                    options: HorizonClient.Options(moon: options.moon, outline: true, version: version))
                let read = HorizonReader.read(h)
                if read == nil { _ = try JSONValue.parse(h) } // not JSON: that error
                guard let set = self.guardHorizon(read, lat, lon) else { throw HorizonRefusedError() }
                checkedAt = env.now()
                return (set, h, checkedAt, nil)
            }
            do {
                if storedSet == nil {
                    let h = try await fetchHorizon(RefractionStore.terrainVersion)
                    ServerReachability.report(true)
                    return h
                }
                if !options.force, let c = checkedAt, env.now() - c < Self.terrainCheckMs { return (storedSet, nil, checkedAt, nil) }
                var o = HorizonClient.Options(area: true, moon: options.moon)
                o.outline = false
                let now = try await HorizonClient.fetchTerrainVersion(env, lat: p.horizon.lat, lon: p.horizon.lon, options: o)
                ServerReachability.report(true)
                if HorizonClient.sameTerrain(now, HorizonClient.terrainOf(storedSet?.header)) {
                    return (storedSet, nil, env.now(), nil)
                }
                notes.add("terrain changed here: horizon downloaded again")
                let v = "\(RefractionStore.terrainVersion).\(now.layers ?? "-").\(now.fine ?? "-").\((now.algo ?? 1).compactString).\(now.base ?? "-")"
                return try await fetchHorizon(v)
            } catch {
                notes.add("horizon", error)
                // the elevation setting's default falls back (on in Israel only) while the server can't be reached: no
                // connection, or no answer from it (a server error). An answer that something is missing or still being
                // built, or a horizon refused here, is an answer (Android 66a82ca).
                if !(error is CancellationError) { ServerReachability.report(Self.serverAnswered(error)) }
                let retry = (error as? HorizonPendingError)?.retryAfterS
                return (cachedHorizon, nil, checkedAt, retry)
            }
        }

        func finish(_ provider: AtmosphereProvider?, normals: WeatherNormals?, forecastFetchedAt: Double?, fromCache: Bool) async -> RefractionData {
            let (horizon, answer, terrainCheckedAt, horizonRetryS) = await horizonTask.value
            if let h = horizon, let answer = answer {
                store.writeHorizon(p.horizon, h, answer: answer, checkedAt: terrainCheckedAt)
            } else if horizon != nil, let at = terrainCheckedAt, at != cached?.terrainCheckedAt {
                store.horizonChecked(p.horizon.id, at: at)
            }
            if let h = horizon?.header { sources.horizon = h["area"]?["name"]?.string ?? "point" }
            let hz = await hazeTask.value
            let haze = hz.haze
            schedule = min(schedule, hz.nextCheckAt)
            sources.hazeForecast = hz.forecastSource
            sources.lightPollution = hz.lightPollution
            if let n = normals { sources.normals = n.name.flatMap { $0.isEmpty ? nil : $0 } ?? n.source ?? n.station }
            return RefractionData(provider: provider, horizon: horizon?.set, horizonJSON: horizon?.header, normals: normals,
                                  forecastFetchedAt: forecastFetchedAt, fromCache: fromCache, haze: haze, notes: notes.all,
                                  horizonRetryS: horizonRetryS, nextCheckAt: nil, retryAt: nil, sources: sources)
        }
        func storeNormals(_ n: WeatherNormals?) {
            guard let n = n, n != cached?.normals, let d = try? JSONEncoder().encode(["normals": n]) else { return }
            store.writeForPlace(p.normals, .normals, d, cell: n.cell.map { .set(.array($0.map { .number($0) })) } ?? .keep)
        }

        guard options.weather else { return await finish(nil, normals: nil, forecastFetchedAt: nil, fromCache: false) }

        var freshForecast: StoredForecast? = nil
        if !options.force, let f = cached?.forecast {
            let runs = await env.runState(ModelRuns.forecastDomains(p.forecast.lat, p.forecast.lon), fetchedAt: f.fetchedAt, fallbackTtlMs: Self.forecastTtlMs)
            if runs.current && (!options.humidity || Self.snapshotHasHumidity(f.table)) && (!options.seaSurface || !Self.snapshotLacksSeaTemperature(f.table)) {
                freshForecast = f
            }
        }
        let usableNormals = options.humidity && cached?.normals != nil && cached?.normals?.sunriseDewC == nil ? nil : cached?.normals

        // ── typical air only ──
        if options.typical {
            let paths = await ServerPathAtmosphere.create(env, lat, lon, days: 1, typical: true)
            if let pf = options.prefetch { await paths.prefetch(pf.from, pf.days) }
            if let e = paths.lastError { notes.add("refraction server: \(messageOf(e))") }
            var normals = usableNormals
            if normals == nil {
                do { normals = try await PointForecasts.openMeteoNormals(env, p.normals.lat, p.normals.lon, humidity: options.humidity, timeout: 60) }
                catch { notes.add("normals", error) }
            }
            storeNormals(normals)
            notes.add("typical air only (the printed range runs past the forecast)")
            sources.climatology = paths.eventCount > 0
            return await finish(DataProviders.chain([paths.provider, normals.flatMap { DataProviders.monthlyClimate($0.climate) }]),
                                normals: normals, forecastFetchedAt: nil, fromCache: false)
        }

        // ── a fresh forecast in storage: no Open-Meteo request ──
        if let fresh = freshForecast {
            var normals = cached?.normals
            if normals == nil {
                do { normals = try await PointForecasts.openMeteoNormals(env, p.normals.lat, p.normals.lon, humidity: options.humidity, timeout: 60) }
                catch {
                    notes.add("Open-Meteo normals", error)
                    normals = try? await PointForecasts.nearestNormals(env, p.normals.lat, p.normals.lon)
                }
            }
            var serverPaths: ServerPathAtmosphere? = nil
            if let pf = options.prefetch {
                let paths = await ServerPathAtmosphere.create(env, lat, lon, days: 1)
                await paths.prefetch(pf.from, pf.days)
                if let e = paths.lastError { notes.add("refraction server: \(messageOf(e))") }
                serverPaths = paths
            }
            storeNormals(normals)
            notes.add("forecast from storage (\((((env.now() - fresh.fetchedAt) / 60000).rounded()).compactString) min old)")
            sources.forecast = "stored"
            sources.climatology = (serverPaths?.eventCount ?? 0) > 0
            return await finish(DataProviders.chain([SnapshotAtmosphereProvider(fresh.table), serverPaths?.provider,
                                                     normals.flatMap { DataProviders.monthlyClimate($0.climate) }]),
                                normals: normals, forecastFetchedAt: fresh.fetchedAt, fromCache: true)
        }

        // ── fetch ──
        let atm = await AutoAtmosphere.load(env, p.forecast.lat, p.forecast.lon, normals: usableNormals, normalsAt: (p.normals.lat, p.normals.lon),
                                            humidity: options.humidity, seaSurface: options.seaSurface,
                                            yesterday: yesterdayFrom(cached?.forecast, at: p.forecast.lon, humidity: options.humidity), notes: notes)
        if let pf = options.prefetch, let paths = atm.paths { await paths.prefetch(pf.from, pf.days) }
        let normals = atm.normals ?? cached?.normals
        storeNormals(normals)
        sources.forecast = atm.forecastSource ?? (atm.paths?.eventCount ?? 0 > 0 && atm.paths?.cycle != nil ? "refraction-server" : nil)
        sources.model = atm.path?.model
        sources.fallbackModel = atm.path?.fbModel
        sources.climatology = (atm.paths?.eventCount ?? 0) > 0
        let gotForecast = atm.forecastPresent || (atm.paths?.eventCount ?? 0) > 0
        let fetchedAt = env.now()
        let provider = atm.provider
        if gotForecast {
            let table = Self.snapshot(provider, from: yesterday(at: p.forecast.lon), days: Self.forecastDays)
            let cell = atm.path?.cell
            let stored = StoredForecast(fetchedAt: fetchedAt, table: table, cell: cell)
            if let d = try? JSONEncoder().encode(stored) {
                store.writeForPlace(p.forecast, .forecast, d, cell: cell.map { .set(.array($0.map { .number($0) })) } ?? .keep)
            }
        } else if let cf = cached?.forecast {
            notes.add("forecast download failed; using the stored one")
            sources.forecast = "stored"
            return await finish(cached?.provider ?? provider, normals: normals, forecastFetchedAt: cf.fetchedAt, fromCache: true)
        }
        return await finish(provider, normals: normals, forecastFetchedAt: gotForecast ? fetchedAt : nil, fromCache: false)
    }

    static func snapshotHasHumidity(_ table: ProviderSnapshot) -> Bool {
        for s in table.values {
            if let path = s.path {
                if path.contains(where: { $0.levels.contains { ($0.td?.isFinite ?? false) || ($0.rh?.isFinite ?? false) } }) { return true }
            } else if (s.dewPointC?.isFinite ?? false) || (s.relativeHumidity?.isFinite ?? false) { return true }
        }
        return false
    }

    static func snapshotLacksSeaTemperature(_ table: ProviderSnapshot) -> Bool {
        table.values.contains { s in s.path?.contains { $0.water == true && !($0.skinC?.isFinite ?? false) } ?? false }
    }
}

/// auto-atmosphere.js as refraction-data.js runs it (wait: true): the path profiles (else, only if they fail, NWS,
/// then Open-Meteo's single point), the server's profiles and the monthly normals, all at once.
enum AutoAtmosphere {
    struct Result {
        var provider: AtmosphereProvider
        var path: OpenMeteoPathAtmosphere?
        var paths: ServerPathAtmosphere?
        var normals: WeatherNormals?
        var forecastSource: String?
        var forecastPresent: Bool
    }

    static func load(_ env: DataEnvironment, _ lat: Double, _ lon: Double, normals given: WeatherNormals?, normalsAt: (Double, Double),
                     humidity: Bool, seaSurface: Bool, yesterday: AtmosphereProvider?, notes: RefractionLoader.Notes) async -> Result {
        let timeout = 20.0, pathTimeout = 60.0
        async let forecastR: (OpenMeteoPathAtmosphere?, AtmosphereProvider?, String?) = {
            var path: OpenMeteoPathAtmosphere? = nil
            do {
                path = try await OpenMeteoPathAtmosphere.create(env, lat, lon, options: .init(humidity: humidity, seaSurfaceTemperature: seaSurface, timeout: pathTimeout))
                if let e = path?.lastError { notes.add("Open-Meteo path profiles (partly)", e) }
            } catch { notes.add("Open-Meteo path profiles", error) }
            if let path = path { return (path, path.provider, "open-meteo-path") }
            // the single-temperature forecast, only now that the paths failed
            do {
                let n = try await PointForecasts.nwsForecast(env, lat, lon, timeout: timeout)
                return (nil, ClosureAtmosphereProvider { d, e, p in n.spec(d, e, p) }, "nws")
            } catch {
                let m = messageOf(error)
                if m.range(of: "\\(404\\)|US only", options: .regularExpression) == nil { notes.add("NWS", error) }
            }
            do {
                let f = try await PointForecasts.openMeteoForecast(env, lat, lon, humidity: humidity, timeout: timeout)
                return (nil, ClosureAtmosphereProvider { d, e, p in f.spec(d, e, p) }, "open-meteo")
            } catch { notes.add("Open-Meteo forecast", error) }
            return (nil, nil, nil)
        }()
        async let pathsR: ServerPathAtmosphere = {
            let p = await ServerPathAtmosphere.create(env, lat, lon, days: 31, timeout: timeout)
            if let e = p.lastError { notes.add("refraction server", e) }
            else if p.eventCount == 0 { notes.add("refraction server: no data for this place (outside its regions?)") }
            return p
        }()
        async let normalsR: WeatherNormals? = given != nil ? given : {
            do { return try await PointForecasts.openMeteoNormals(env, normalsAt.0, normalsAt.1, humidity: humidity, timeout: timeout) }
            catch { notes.add("Open-Meteo normals", error) }
            return try? await PointForecasts.nearestNormals(env, normalsAt.0, normalsAt.1, timeout: timeout)
        }()
        let (fcst, paths, normals) = await (forecastR, pathsR, normalsR)
        let provider = DataProviders.chain([fcst.1, yesterday, paths.provider, normals.flatMap { DataProviders.monthlyClimate($0.climate) }])
        return Result(provider: provider, path: fcst.0, paths: paths, normals: normals, forecastSource: fcst.2, forecastPresent: fcst.1 != nil)
    }
}
