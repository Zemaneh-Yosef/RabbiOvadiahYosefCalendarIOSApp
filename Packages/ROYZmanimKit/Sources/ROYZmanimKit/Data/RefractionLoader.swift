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
    /// When the visible sunrise's own air (along the path from the point it is seen from) was; nil = it has the place's.
    public var netzFetchedAt: Double? = nil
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
    /// `horizon` is only the forecast days' directions (`Options.quick`): this downloads the whole and stores it; nil when it can't be had.
    public var loadRest: (@Sendable () async -> HorizonSet?)? = nil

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
    /// The visible sunrise's own air.
    var netz: NetzAir?
    public var netzFetchedAt: Double? { netz?.fetchedAt }

    /// The best provider available without network: the stored forecast (then the normals), else the normals alone; the visible sunrise's
    /// own air beside it.
    public var provider: AtmosphereProvider? {
        let own = forecast.map { RefractionLoader.providerFromSnapshot($0.table, normals) } ?? normals.flatMap { DataProviders.monthlyClimate($0.climate) }
        guard let netz = netz else { return own }
        return VisibleAirProvider.with(own ?? ClosureAtmosphereProvider { _, _, _ in nil }, [netz.table])
    }
}

/// A stored forecast: the provider's results for yesterday .. +33 days, stamped with when it was fetched.
public struct StoredForecast: Codable, Sendable {
    public var fetchedAt: Double
    public var table: ProviderSnapshot
    /// The centre of the weather model's cell Open-Meteo answered from (nil: its source reported none).
    public var cell: [Double]?
    /// "path": Open-Meteo's profiles along the line of sight; "fallback": another source's, asked for again at the next load.
    var kind: String?
    /// Part of the download failed (a model, or the sea temperatures).
    var partial: Bool?
    /// The last day it reaches (ISO).
    var through: String?

    /// (one stored before `kind`: only the path profiles report a cell)
    var isPath: Bool { kind.map { $0 == "path" } ?? (cell != nil) }
    var isPartial: Bool { partial ?? false }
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
    /// Whether the visible sunset too has air of its own, along the path from the point it is seen from. Off: nothing is worked out,
    /// downloaded or stored for it, and it has the place's air.
    public static let visibleSunsetAir = false
    /// An outdated horizon's place is asked for again after this (the server is computing it).
    static let outdatedRetryS = 60.0
    /// A GFS run is on the server about this long after its time.
    static let gfsPublishDelayMs = 5.0 * 60 * 60 * 1000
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
        /// On a place's first visit, only the forecast days' directions of the horizon at first (`RefractionData.loadRest` gives the whole).
        public var quick = false
        public var visibleSunsetAir = RefractionLoader.visibleSunsetAir
        /// The events whose visible time has air of its own.
        var ownAir: [SolarEvent] { visibleSunsetAir ? [.sunrise, .sunset] : [.sunrise] }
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

    /// The last day of the forecast downloaded at this longitude.
    public func lastForecastDay(at lon: Double) -> PlainDate {
        let today = yesterday(at: lon).adding(days: 1)
        return today.adding(days: OpenMeteoModels.forecastDays(OpenMeteoModels.dayOfWeek(today)) - 1)
    }

    /// When a server's run (its cycle, "yyyymmddhh") was out, epoch ms; 0: not known.
    static func serverRunAvailableAt(_ cycle: String?) -> Double {
        guard let c = cycle, c.count == 10, c.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(c) else { return 0 }
        return UTCCalendar.epochMs(n / 1_000_000, n / 10_000 % 100, n / 100 % 100, Double(n % 100)) + gfsPublishDelayMs
    }

    /// Only the events a provider has forecast path profiles for.
    static func pathEventsOnly(_ p: AtmosphereProvider) -> AtmosphereProvider {
        ClosureAtmosphereProvider { d, e, at in
            p.atmosphere(on: d, event: e, at: at).flatMap { $0.path != nil && !($0.key ?? "").hasPrefix("srv|climatology") ? $0 : nil }
        }
    }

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
        return HazeData(normals: store.shared(st.normals), forecast: fresh ? st.forecast : nil, blpCdM2: blp,
                        forecastFetchedAt: fresh ? st.forecastFetchedAt : nil, normalsRange: st.normalsRange, source: st.source,
                        forecastSource: fresh ? st.forecastSource : nil, aodScale: st.aodScale.flatMap { $0.isFinite ? $0 : nil })
    }

    func readStored(_ lat: Double, _ lon: Double, ownAir: [SolarEvent] = Options().ownAir) -> Stored {
        let places = store.placesFor(lat, lon)
        var stat = store.readHorizon(places.horizon.id)
        var forecast = store.readDecoded(RefractionStore.key(.forecast, places.forecast.id), StoredForecast.self)
        let storedNormals = store.readJSON(RefractionStore.key(.normals, places.normals.id))?["normals"]
        let storedHaze = store.readDecoded(RefractionStore.key(.haze, places.haze.id), StoredHaze.self)
        let sky = store.readJSON(RefractionStore.key(.sky, places.sky.id))
        if let f = forecast, env.now() - f.fetchedAt > Self.forecastMaxAgeMs { forecast = nil }
        var netz = store.readDecoded(RefractionStore.key(.netz, places.horizon.id), NetzAir.self)
        // (one stored without an event that now has its own is of no use)
        if let n = netz, env.now() - n.fetchedAt > Self.forecastMaxAgeMs
            || !ownAir.allSatisfy({ ev in n.points.keys.contains { $0.hasSuffix(VisibleAirProvider.name(ev)) } }) { netz = nil }
        netz = netz?.only(ownAir)
        if let f = forecast { forecast?.table = store.shared(f.table) }
        if let n = netz { netz?.table = store.sharedNetz(n.table) }
        let skyBlp = sky?["blpCdM2"]?.number
        let haze = hazeFromStored(storedHaze, blp: skyBlp)
        let normals = storedNormals.flatMap { try? $0.decode(WeatherNormals.self) }
        if stat == nil && forecast == nil && haze == nil && normals == nil && netz == nil { return Stored(places: places, cached: nil, skyBlp: skyBlp, hasSky: sky != nil) }
        var h = guardHorizon(stat?.horizon, lat, lon)
        // (before it is used: read from JSON, it is all in memory)
        if h != nil, let read = stat, read.jsonSize != nil, let packed = store.packHorizon(places.horizon.id, read) {
            stat = packed
            h = packed.horizon
        }
        h?.set.holdWeek(from: yesterday(at: lon), latitude: lat)
        return Stored(places: places, cached: CachedRefraction(horizon: h?.set, horizonJSON: h?.header, normals: normals, forecast: forecast, haze: haze,
                                                              terrainCheckedAt: stat?.checkedAt, netz: netz), skyBlp: skyBlp, hasSky: sky != nil)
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
                let p = DataGrids.sky(skySpot.lat, skySpot.lon)
                pixel = .object(["row": .number(Double(p.row)), "col": .number(Double(p.col))])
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
        let notes = Notes()
        async let envelopeNote: String? = options.weather ? loadClimateEnvelope(lat, lon) : nil
        var netzTask: Task<[NetzAir], Never>?
        var data = await loadNow(lat, lon, options, notes, &schedule, &netzTask)
        if let n = await envelopeNote { notes.add(n) }
        let netz = await netzTask?.value ?? []
        data.netzFetchedAt = netz.first?.fetchedAt
        data.provider = data.provider.map { VisibleAirProvider.with($0, netz.enumerated().map { $0.offset == 0 ? store.sharedNetz($0.element.table) : $0.element.table }) }
        data.notes = notes.all
        for at in [data.forecastFetchedAt, data.netzFetchedAt] {
            guard let at = at else { continue }
            let runs = await env.runState(ModelRuns.forecastDomains(lat, lon), fetchedAt: at, fallbackTtlMs: Self.forecastTtlMs)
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

    /// The visible sunrise's own air, stored with the horizon of `place`: what is stored while it is current, else our server's or
    /// downloaded. The first that has a date is used.
    private func loadNetzAir(_ set: HorizonSet?, _ place: RefractionStore.Spot, stored: NetzAir?, _ options: Options, _ shared: WeatherCells,
                             _ notes: Notes, _ serverAir: Task<ServerAir?, Never>?) async -> [NetzAir] {
        guard let set = set, !set.points.isEmpty else { return stored.map { [$0] } ?? [] }
        let stamp = NetzAir.stamp(set)
        let known = stored?.horizon == stamp ? stored : nil
        let kept = known.map { [$0] } ?? []
        let last = lastForecastDay(at: place.lon)
        if !options.force, let k = known, k.through >= last.description, !options.humidity || Self.snapshotHasHumidity(k.table),
           !options.seaSurface || !Self.snapshotLacksSeaTemperature(k.table),
           await env.runState(ModelRuns.forecastDomains(place.lat, place.lon), fetchedAt: k.fetchedAt, fallbackTtlMs: Self.forecastTtlMs).current { return kept }
        func keep(_ air: NetzAir) {
            if let d = try? JSONEncoder().encode(air) { store.writeForPlace(place, .netz, d, cell: .keep) }
        }
        // from the same points: the server's horizon of this area is the one here
        if let sent = await serverAir?.value?.netz, sent.horizon == stamp, sent.through >= last.description {
            let air = sent.only(options.ownAir)
            keep(air)
            return [air]
        }
        // Open-Meteo said to wait: no use finding the points
        if await env.openMeteoBlockedUntil() > 0 { return kept }
        var dates: [PlainDate] = []
        var d = yesterday(at: place.lon)
        while d.epochDay <= last.epochDay { dates.append(d); d = d.adding(days: 1) }
        do {
            let points = await NetzAir.findPoints(set, place.lat, place.lon, dates, known: known, events: options.ownAir)
            let got = try await NetzAir.fetch(env, points, events: options.ownAir,
                                              options: .init(humidity: options.humidity, seaSurfaceTemperature: options.seaSurface, shared: shared))
            guard let (air, problem) = got, !air.table.isEmpty else { return kept }
            if let problem = problem {
                notes.add("netz's own air (partly)", problem)
                return [air] + kept
            }
            keep(air)
            return [air]
        } catch {
            notes.add("netz's own air: \(messageOf(error))\(known != nil ? "; using the stored one" : "")")
            return kept
        }
    }

    /// The horizon to use, the server's answer when it was downloaded, when the terrain was checked, and when to ask again.
    private typealias HorizonOutcome = (horizon: StoredHorizonSet?, answer: Data?, checkedAt: Double?, retryS: Double?)

    private func loadNow(_ lat: Double, _ lon: Double, _ options: Options, _ notes: Notes, _ schedule: inout Double,
                         _ netzTask: inout Task<[NetzAir], Never>?) async -> RefractionData {
        store.refresh()
        let stored = readStored(lat, lon, ownAir: options.ownAir)
        let p = stored.places, cached = stored.cached
        var seen = Set<String>()
        store.inUse = p.all.map { $0.id }.filter { seen.insert($0).inserted }
        var sources = RefractionStatus.Sources()
        let env = self.env
        // a forced reload asks Open-Meteo again even while a 429's wait runs
        if options.force { await env.quota.unblock() }

        // ── haze (alongside the rest) ──
        let skyBlp = stored.skyBlp
        let hazeTask = Task { () -> HazeOutcome in
            options.haze ? await self.loadHaze(p.haze.lat, p.haze.lon, notes: notes, force: options.force, reference: false, sky: p.sky, storedBlp: skyBlp)
                : HazeOutcome()
        }

        // ── the horizon: the stored one, checked about once a day against the server's terrain ──
        // The base level comes from the person's own candidates (OwnBases), so the horizon is asked for without its points'
        let cachedHorizon = cached.flatMap { c in c.horizonJSON.flatMap { j in c.horizon.map { StoredHorizonSet(header: j, set: $0) } } }
        let storedSet = !options.moon || cachedHorizon?.set.moon != nil ? cachedHorizon : nil
        let checkedBefore = cached?.terrainCheckedAt
        let firstDays = options.quick && !options.moon && cachedHorizon == nil
            ? HorizonWindow(from: yesterday(at: p.horizon.lon).description, to: lastForecastDay(at: p.horizon.lon).description) : nil
        @Sendable func fetchHorizon(_ version: String, days: HorizonWindow? = nil, base: Bool = false) async throws -> HorizonOutcome {
            var o = HorizonClient.Options(moon: options.moon, outline: true, version: version)
            o.base = base
            o.needed = true
            // with nothing stored, one from before the server's last change is better than none meanwhile
            o.stale = cachedHorizon == nil
            o.days = days
            let h = try await HorizonClient.fetchHorizonForArea(env, lat: p.horizon.lat, lon: p.horizon.lon, options: o)
            let read = HorizonReader.read(h)
            if read == nil { _ = try JSONValue.parse(h) } // not JSON: that error
            guard let set = self.guardHorizon(read, lat, lon) else { throw HorizonRefusedError() }
            // (an outdated one is compared with the server's terrain the next time, and replaced once the new one is there)
            let outdated = set.set.outdated == true
            return (set, h, outdated ? nil : env.now(), outdated ? Self.outdatedRetryS : nil)
        }
        let areaTask = Task { () -> HorizonOutcome in
            if !options.terrain { return (nil, nil, nil, nil) }
            do {
                guard let storedSet = storedSet else {
                    let h = try await fetchHorizon(RefractionStore.terrainVersion, days: firstDays)
                    ServerReachability.report(true)
                    return h
                }
                if !options.force, let c = checkedBefore, env.now() - c < Self.terrainCheckMs { return (storedSet, nil, checkedBefore, nil) }
                var o = HorizonClient.Options(area: true, moon: options.moon)
                o.outline = false
                let now = try await HorizonClient.fetchTerrainVersion(env, lat: p.horizon.lat, lon: p.horizon.lon, options: o)
                ServerReachability.report(true)
                if HorizonClient.sameTerrain(now, HorizonClient.terrainOf(storedSet.header)) { return (storedSet, nil, env.now(), nil) }
                notes.add("terrain changed here: horizon downloaded again")
                let v = "\(RefractionStore.terrainVersion).\(now.layers ?? "-").\(now.fine ?? "-").\((now.algo ?? 1).compactString).\(now.base ?? "-").\(now.boundary ?? "-")"
                return try await fetchHorizon(v)
            } catch {
                notes.add("horizon", error)
                // the elevation setting's default falls back (on in Israel only) while the server can't be reached: no
                // connection, or no answer from it (a server error). An answer that something is missing or still being
                // built, or a horizon refused here, is an answer (Android 66a82ca).
                if !(error is CancellationError) { ServerReachability.report(Self.serverAnswered(error)) }
                return (cachedHorizon, nil, checkedBefore, (error as? HorizonPendingError)?.retryAfterS)
            }
        }
        // the person's own base level, with the horizon, so that the first times shown are already theirs
        let heightM = options.terrain && !options.typical ? options.heightM.flatMap { $0.isFinite ? $0 : nil } : nil
        let early = cachedHorizon == nil ? heightM.map { ownBases.early(lat, lon, heightM: $0) } : nil
        let horizonTask = Task { () -> HorizonOutcome in
            var outcome = await areaTask.value
            guard let h = options.heightM, let set = outcome.horizon?.set else { return outcome }
            if let problem = await self.ownBases.load(lat, lon, heightM: h, set: set, announce: false, early: early) { notes.add(problem) }
            // without it what stands in is one kept nearby, else the vantage points' candidates: so the horizon that has those
            if h.isFinite, set.baseLeftOut == true, set.carriesBase, self.ownBases.find(lat, lon, heightM: h, set: set) == nil,
               self.ownBases.standIn(lat, lon, set: set) == nil {
                do { outcome = try await fetchHorizon(RefractionStore.terrainVersion, base: true) } catch { notes.add("horizon with base levels", error) }
            }
            return outcome
        }

        func finish(_ provider: AtmosphereProvider?, normals: WeatherNormals?, forecastFetchedAt: Double?, fromCache: Bool) async -> RefractionData {
            let (got, answer, terrainCheckedAt, horizonRetryS) = await horizonTask.value
            var horizon = got
            // (a first part is not kept: loadRest stores the whole)
            let part = horizon?.set.window != nil
            if let h = horizon, let answer = answer {
                if !part {
                    horizon = store.writeHorizon(p.horizon, h, answer: answer, checkedAt: terrainCheckedAt)
                    horizon?.set.holdWeek(from: yesterday(at: lon), latitude: lat)
                }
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
            var data = RefractionData(provider: provider, horizon: horizon?.set, horizonJSON: horizon?.header, normals: normals,
                                      forecastFetchedAt: forecastFetchedAt, fromCache: fromCache, haze: haze, notes: notes.all,
                                      horizonRetryS: horizonRetryS, nextCheckAt: nil, retryAt: nil, sources: sources)
            if part {
                data.loadRest = { [store, week = yesterday(at: lon)] in
                    guard let whole = try? await fetchHorizon(RefractionStore.terrainVersion), let h = whole.horizon, let answer = whole.answer else { return nil }
                    let set = store.writeHorizon(p.horizon, h, answer: answer, checkedAt: whole.checkedAt).set
                    set.holdWeek(from: week, latitude: lat)
                    return set
                }
            }
            return data
        }
        func storeNormals(_ n: WeatherNormals?) {
            guard let n = n, n != cached?.normals, let d = try? JSONEncoder().encode(["normals": n]) else { return }
            store.writeForPlace(p.normals, .normals, d, cell: n.cell.map { .set(.array($0.map { .number($0) })) } ?? .keep)
        }
        func climate(_ n: WeatherNormals?) -> AtmosphereProvider? { n.flatMap { DataProviders.monthlyClimate($0.climate) } }

        guard options.weather else { return await finish(nil, normals: nil, forecastFetchedAt: nil, fromCache: false) }

        let lastDay = lastForecastDay(at: p.forecast.lon)
        var freshForecast: StoredForecast? = nil
        if !options.force, !options.typical, let f = cached?.forecast {
            let runs = await env.runState(ModelRuns.forecastDomains(p.forecast.lat, p.forecast.lon), fetchedAt: f.fetchedAt, fallbackTtlMs: Self.forecastTtlMs)
            let blocked = await env.openMeteoBlockedUntil() > 0
            // a stored fallback is never current: Open-Meteo is asked again (unless a 429's wait still runs)
            if runs.current, f.isPath && !f.isPartial || blocked, (f.through ?? "") >= lastDay.description,
               !options.humidity || Self.snapshotHasHumidity(f.table), !options.seaSurface || !Self.snapshotLacksSeaTemperature(f.table) {
                freshForecast = f
            }
        }
        let usableNormals = options.humidity && cached?.normals != nil && cached?.normals?.sunriseDewC == nil ? nil : cached?.normals

        /// cells the place's air and the visible sunrise's share
        let shared = WeatherCells()
        let serverAir = options.typical || freshForecast != nil ? nil : Task {
            await ServerAir.request(env, p.forecast.lat, p.forecast.lon, humidity: options.humidity, seaSurface: options.seaSurface, through: lastDay)
        }
        if !options.typical {
            // from the area's vantage points: it needs no base level of this location's own
            let storedNetz = cached?.netz
            netzTask = Task { await self.loadNetzAir(await areaTask.value.horizon?.set, p.horizon, stored: storedNetz, options, shared, notes, serverAir) }
        }

        // ── typical air only ──
        if options.typical {
            let paths = await ServerPathAtmosphere.create(env, lat, lon, days: 1, typical: true)
            var complete = true
            if let pf = options.prefetch { complete = await paths.prefetch(pf.from, pf.days) }
            if let e = paths.lastError { notes.add("refraction server: \(messageOf(e))") }
            var normals = usableNormals
            if normals == nil {
                do { normals = try await PointForecasts.openMeteoNormals(env, p.normals.lat, p.normals.lon, humidity: options.humidity, timeout: 60) }
                catch { notes.add("normals", error) }
            }
            storeNormals(normals)
            notes.add("typical air only (the printed range runs past the forecast)")
            // the days of a print all from one source
            let serverPaths = complete || normals == nil ? paths : nil
            if serverPaths == nil { notes.add("part of the server's typical air is missing: the monthly averages for every day") }
            sources.climatology = (serverPaths?.eventCount ?? 0) > 0
            return await finish(DataProviders.chain([serverPaths?.provider, climate(normals)]), normals: normals, forecastFetchedAt: nil, fromCache: false)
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
            return await finish(DataProviders.chain([SnapshotAtmosphereProvider(fresh.table), serverPaths?.provider, climate(normals)]),
                                normals: normals, forecastFetchedAt: fresh.fetchedAt, fromCache: true)
        }

        // ── fetch ──
        let atm = await AutoAtmosphere.load(env, p.forecast.lat, p.forecast.lon, normals: usableNormals, normalsAt: (p.normals.lat, p.normals.lon),
                                            humidity: options.humidity, seaSurface: options.seaSurface, serverAir: serverAir, shared: shared, notes: notes)
        if let pf = options.prefetch, let paths = atm.paths { await paths.prefetch(pf.from, pf.days) }
        let normals = atm.normals ?? cached?.normals
        storeNormals(normals)
        sources.forecast = atm.forecastSource ?? (atm.paths?.eventCount ?? 0 > 0 && atm.paths?.cycle != nil ? "refraction-server" : nil)
        sources.model = atm.path?.model
        sources.fallbackModel = atm.path?.fallbackModel
        sources.climatology = (atm.paths?.eventCount ?? 0) > 0
        let gotForecast = atm.forecastPresent || (atm.paths?.eventCount ?? 0) > 0
        let fetchedAt = env.now()
        let provider = atm.provider
        // incomplete: the path profiles came back, but a model or the sea temperatures failed
        let partial = atm.path?.problem != nil

        // A stored path forecast and a download that is not a complete one: the stored one is used with it, and kept rather than overwritten
        if atm.path == nil || partial, let old = cached?.forecast, old.isPath {
            let age = "\(((fetchedAt - old.fetchedAt) / 60000).rounded().compactString) min old"
            let newer = Self.serverRunAvailableAt(atm.paths?.cycle) > old.fetchedAt, serverNewer = !partial && newer
            notes.add(partial ? "path forecast incomplete; the stored one (\(age)) fills in and is kept"
                      : serverNewer ? "path forecast download failed; the server's newer run along the path first, then the stored one (\(age))"
                      : "path forecast download failed; using the stored one (\(age))")
            let fromStore = Self.pathEventsOnly(SnapshotAtmosphereProvider(old.table))
            let head: [AtmosphereProvider?] = partial ? [atm.path?.provider, fromStore] : serverNewer ? [atm.paths?.forecastProvider, fromStore] : [fromStore]
            if !partial && !serverNewer { sources.forecast = "stored" }
            // what the times rest on: the new download when it is in use, else the stored one
            return await finish(DataProviders.chain(head + [provider, climate(normals)]), normals: normals,
                                forecastFetchedAt: partial || serverNewer ? fetchedAt : old.fetchedAt, fromCache: !partial && !serverNewer)
        }
        var inUse = provider
        if gotForecast {
            let table = store.shared(Self.snapshot(provider, from: yesterday(at: p.forecast.lon), days: Self.forecastDays))
            let cell = atm.path?.cell
            let new = StoredForecast(fetchedAt: fetchedAt, table: table, cell: cell, kind: atm.path != nil ? "path" : "fallback",
                                     partial: partial ? true : nil, through: lastDay.description)
            if let d = try? JSONEncoder().encode(new) {
                // (a complete one may have been stored meanwhile)
                store.writeForPlace(p.forecast, .forecast, d, cell: cell.map { .set(.array($0.map { .number($0) })) } ?? .keep, unless: partial ? { now in
                    guard let f = try? JSONDecoder().decode(StoredForecast.self, from: now) else { return false }
                    return f.isPath && !f.isPartial && env.now() - f.fetchedAt <= Self.forecastMaxAgeMs
                } : nil)
            }
            // as it is read back from storage: the download itself holds every hour of every cell it asked for (a print needs the days past it)
            if options.prefetch == nil { inUse = DataProviders.chain([SnapshotAtmosphereProvider(table), climate(normals)]) }
        } else if let cf = cached?.forecast {
            notes.add("forecast download failed; using the stored one")
            sources.forecast = "stored"
            return await finish(DataProviders.chain([SnapshotAtmosphereProvider(cf.table), climate(cached?.normals)]), normals: normals,
                                forecastFetchedAt: cf.fetchedAt, fromCache: true)
        }
        return await finish(inUse, normals: normals, forecastFetchedAt: gotForecast ? fetchedAt : nil, fromCache: false)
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
    /// The path profiles, from our server ready made or worked out here.
    struct Path {
        let provider: AtmosphereProvider
        let model: String
        let fallbackModel: String?
        let cell: [Double]?
        /// What is missing from them.
        let problem: Error?
    }

    struct Result {
        var provider: AtmosphereProvider
        var path: Path?
        var paths: ServerPathAtmosphere?
        var normals: WeatherNormals?
        var forecastSource: String?
        var forecastPresent: Bool
    }

    static func load(_ env: DataEnvironment, _ lat: Double, _ lon: Double, normals given: WeatherNormals?, normalsAt: (Double, Double),
                     humidity: Bool, seaSurface: Bool, serverAir: Task<ServerAir?, Never>?, shared: WeatherCells, notes: RefractionLoader.Notes) async -> Result {
        let timeout = 20.0, pathTimeout = 60.0
        async let forecastR: (Path?, AtmosphereProvider?, String?) = {
            if let a = await serverAir?.value {
                let path = Path(provider: SnapshotAtmosphereProvider(a.place.table), model: a.place.model, fallbackModel: a.place.fallbackModel, cell: a.place.cell, problem: nil)
                return (path, path.provider, "open-meteo-path")
            }
            do {
                let p = try await OpenMeteoPathAtmosphere.create(env, lat, lon, options: .init(humidity: humidity, seaSurfaceTemperature: seaSurface,
                                                                                              timeout: pathTimeout, shared: shared))
                if let e = p.lastError { notes.add("Open-Meteo path profiles (partly)", e) }
                return (Path(provider: p.provider, model: p.model, fallbackModel: p.fbModel, cell: p.cell, problem: p.lastError), p.provider, "open-meteo-path")
            } catch { notes.add("Open-Meteo path profiles", error) }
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
        // without the path profiles: the server's forecast along the path (GFS, about 7 days), then the single temperature for the dates it
        // doesn't reach
        let provider = DataProviders.chain((fcst.0 != nil ? [fcst.1] : [paths.forecastProvider, fcst.1]) + [paths.provider, normals.flatMap { DataProviders.monthlyClimate($0.climate) }])
        return Result(provider: provider, path: fcst.0, paths: paths, normals: normals, forecastSource: fcst.2, forecastPresent: fcst.1 != nil)
    }
}
