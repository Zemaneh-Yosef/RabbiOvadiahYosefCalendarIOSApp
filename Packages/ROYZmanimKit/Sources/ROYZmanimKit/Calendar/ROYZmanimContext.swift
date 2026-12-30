// ROYZmanimContext.swift — a place's weather, terrain and haze data with the settings, the shared calculator (per
// latitude) and the expensive per-day results (visible sunrise, base levels, haze delays), shared by every calendar made
// from it (the Android app's RefractionSupport caches).

import Foundation
import KosherSwift

/// A place's refraction data and settings, with the caches every ``ROYZmanimCalendar`` built from it shares.
/// Thread-safe. Make a new one when the data change; for other settings on the same data use ``with(settings:)``, which
/// keeps the ray traces.
public final class ROYZmanimContext: @unchecked Sendable {
    /// Actual air at sunrise / sunset; nil = the calculator's standard 34.48' refraction.
    public let atmosphereProvider: AtmosphereProvider?
    /// The place's monthly average air alone (nil = none: standard air), which the reference day of the degree-based times is worked
    /// out in, so that one day's weather doesn't move a year.
    public let monthlyProvider: AtmosphereProvider?
    /// The terrain horizon set (visible sunrise, base level); nil = none.
    public let horizon: HorizonSet?
    /// Evening haze and light pollution (haze delay of Tzet Melakha); nil = none.
    public let haze: HazeData?
    public let settings: ROYZmanimSettings
    /// What the visible sunrise depends on, stable across launches (``VisibleSunriseStore``): the forecast's download time,
    /// the normals, the horizon's contents and the refraction settings. nil = not stored (data of unknown origin).
    let fingerprint: String?
    /// The places' own base levels (the provider's); nil: the nearest vantage point's candidates are used.
    let ownBases: OwnBases?

    /// What depends only on the data and the refraction physics: kept by ``with(settings:)`` when that is unchanged.
    final class Traces: @unchecked Sendable {
        let lock = NSCondition()
        var calculators: [String: ROYSPACalculator] = [:]
        var tracers: [String: ROYSPACalculator] = [:]
        var equinoxCalculators: [String: ROYSPACalculator] = [:]
        /// The latitudes that have calculators, the last used last. Nearby places share the data, so a phone that moves would add one after
        /// another, each with its own results.
        private var latitudes: [String] = []
        private static let maxLatitudes = 4

        /// The key of a latitude's calculators, letting go of those used longest ago. The lock is held.
        func latitude(_ geo: GeoLocation) -> String {
            let key = String(format: "%.6f", geo.getLatitude())
            if latitudes.last == key { return key }
            latitudes.removeAll { $0 == key }
            latitudes.append(key)
            if latitudes.count > Self.maxLatitudes {
                let old = latitudes.removeFirst()
                calculators[old] = nil
                tracers[old] = nil
                equinoxCalculators[old] = nil
            }
            return key
        }
        var visible: [String: Double] = [:]
        var baseLevels: [String: SetBaseLevel?] = [:]
        var deferred: Set<String> = []
        /// The keys being made right now (another thread asking for one waits for it).
        var making: Set<String> = []
    }
    private let traces: Traces
    private let lock = NSLock()
    private var hazeDelays: [String: StarNightfall.HazeDelay] = [:]

    /// The data as loaded; a data switch that is off in `settings` drops that data. `weatherStamp`: what identifies the
    /// weather data across launches (the forecast's download time, the normals), so the visible sunrises computed from
    /// them can be stored; nil = they are not stored (unless there is no weather: standard air is always the same).
    public init(settings: ROYZmanimSettings, atmosphereProvider: AtmosphereProvider? = nil, monthlyProvider: AtmosphereProvider? = nil,
                horizon: HorizonSet? = nil, haze: HazeData? = nil, weatherStamp: String? = nil, ownBases: OwnBases? = nil) {
        self.settings = settings
        self.ownBases = ownBases
        self.atmosphereProvider = settings.weather ? atmosphereProvider : nil
        self.monthlyProvider = settings.weather ? monthlyProvider : nil
        self.horizon = settings.terrain ? horizon : nil
        self.haze = settings.haze ? haze : nil
        fingerprint = Self.fingerprint(settings, provider: self.atmosphereProvider, weatherStamp: weatherStamp, horizon: self.horizon)
        traces = Traces()
    }

    private init(settings: ROYZmanimSettings, from other: ROYZmanimContext, traces: Traces, horizon whole: HorizonSet? = nil) {
        self.settings = settings
        ownBases = other.ownBases
        atmosphereProvider = settings.weather ? other.atmosphereProvider : nil
        monthlyProvider = settings.weather ? other.monthlyProvider : nil
        horizon = settings.terrain ? whole ?? other.horizon : nil
        haze = settings.haze ? other.haze : nil
        fingerprint = Self.fingerprint(settings, provider: atmosphereProvider,
                                       weatherStamp: other.fingerprint.flatMap { $0.split(separator: "#").first.map(String.init) },
                                       horizon: horizon)
        self.traces = traces
    }

    /// From a load (RefractionLoader.load).
    public convenience init(settings: ROYZmanimSettings, data: RefractionData, ownBases: OwnBases? = nil) {
        self.init(settings: settings, atmosphereProvider: data.provider,
                  monthlyProvider: data.normals.flatMap { DataProviders.monthlyClimate($0.climate) }, horizon: data.horizon, haze: data.haze,
                  weatherStamp: Self.weatherStamp(forecastFetchedAt: data.forecastFetchedAt, normals: data.normals != nil, netzFetchedAt: data.netzFetchedAt), ownBases: ownBases)
    }

    /// From what is stored (RefractionLoader.readCached), without network.
    public convenience init(settings: ROYZmanimSettings, cached: CachedRefraction?, ownBases: OwnBases? = nil) {
        self.init(settings: settings, atmosphereProvider: cached?.provider,
                  monthlyProvider: cached?.normals.flatMap { DataProviders.monthlyClimate($0.climate) }, horizon: cached?.horizon, haze: cached?.haze,
                  weatherStamp: Self.weatherStamp(forecastFetchedAt: cached?.forecast?.fetchedAt, normals: cached?.normals != nil, netzFetchedAt: cached?.netzFetchedAt), ownBases: ownBases)
    }

    static func weatherStamp(forecastFetchedAt: Double?, normals: Bool, netzFetchedAt: Double? = nil) -> String {
        func at(_ ms: Double?) -> String { ms.map { String(Int64($0)) } ?? "none" }
        return "\(at(forecastFetchedAt))|\(normals)|\(at(netzFetchedAt))"
    }

    /// The weather stamp, "#", then the horizon's contents and the refraction settings (Android's RefractionSupport.fingerprint).
    static func fingerprint(_ settings: ROYZmanimSettings, provider: AtmosphereProvider?, weatherStamp: String?, horizon: HorizonSet?) -> String? {
        let weather: String
        if provider == nil { weather = "standard" } else if let w = weatherStamp { weather = w } else { return nil }
        var h: UInt64 = 17
        func mix(_ v: Double) { h = h &* 31 &+ v.bitPattern }
        // the server's name for a horizon: the same for a part of it and the whole, whose times are the same
        let id = horizon?.id
        for p in id == nil ? horizon?.points ?? [] : [] {
            mix(p.lat); mix(p.lon); mix(p.height)
            for ev in [SolarEvent.sunrise, .sunset] {
                guard let profile = p.horizon(ev) else { mix(-1); continue }
                mix(Double(profile.count))
                for q in profile { mix(q.azimuthDeg); mix(q.distanceKm ?? .nan); mix(q.heightM ?? .nan); mix(q.elevationDeg ?? .nan) }
            }
        }
        // "inv1": netz with the inversion correction; "spots1": every vantage spot of a set with full horizons (times stored
        // before either are traced again); "floor1": a floor's level horizon only where its surface is known to be there;
        // "edge1": the Sun's whole edge against the terrain, not 24 points of it; "hour1": the forecast read at the event's hour by
        // the true Sun, not the mean one (OpenMeteoModels.eventTime); "air1": the air's bends at the forecast's own heights exact,
        // not smeared over 2 m (ColumnTable); "ray1": rays traced with steps that end at every height the forecast gives (RayTracer);
        // "held1": a sunrise whose horizon ray the forecast's air holds worked out in average air; "w3": the three-second rule (SunriseRule);
        // "event1": only the vantage spots kept for the event (HorizonSet.eventSpots)
        return "\(weather)#\(id ?? String(h, radix: 16))|\(settings.humidity)|\(settings.seaSurfaceLayer)|inv1|spots1|floor1|edge1|hour1|air1|ray1|held1|w3|event1|v\(airVersion)"
    }

    /// No data at all: standard air.
    public static func standard(_ settings: ROYZmanimSettings) -> ROYZmanimContext { ROYZmanimContext(settings: settings) }

    /// The same data with other settings. The ray traces already done are kept when the refraction physics is the same
    /// (data switches, humidity, sea surface). A data switch turned on finds no data here: load again.
    public func with(settings new: ROYZmanimSettings) -> ROYZmanimContext {
        let old = settings
        let samePhysics = new.weather == old.weather && new.terrain == old.terrain && new.humidity == old.humidity
            && new.seaSurfaceLayer == old.seaSurfaceLayer
        return ROYZmanimContext(settings: new, from: self, traces: samePhysics ? traces : Traces())
    }

    /// The place has a base level (per day it may still have none for the Sun's direction, and that day counts as before).
    public var baseLevelAvailable: Bool { horizon?.carriesBase ?? false }

    /// The same data with the whole of the horizon it had a part of; the times already worked out stay.
    func with(whole: HorizonSet) -> ROYZmanimContext {
        ROYZmanimContext(settings: settings, from: self, traces: whole.id != nil && whole.id == horizon?.id ? traces : Traces(), horizon: whole)
    }

    /// The base level is used: available, and elevation in effect. (The terrain itself is there either way, for the visible sunrise.)
    public var usesBaseLevel: Bool { resolvedUseElevation && baseLevelAvailable }

    /// The elevation rule (ElevationChoice.resolved): the user's explicit choice wins; unset = on, unless the refraction
    /// server can't be reached, then on in Israel only.
    public var resolvedUseElevation: Bool { settings.elevationChoice.resolved(inIsrael: settings.inIsrael) }

    // ── shared state ──

    /// One calculator per latitude (the Earth's radius depends on it).
    func calculator(for geo: GeoLocation) -> ROYSPACalculator {
        traces.lock.lock(); defer { traces.lock.unlock() }
        let key = traces.latitude(geo)
        if let c = traces.calculators[key] { return c }
        let c = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: atmosphereProvider,
                                            humidity: settings.humidity, seaSurfaceLayer: settings.seaSurfaceLayer)
        traces.calculators[key] = c
        return c
    }

    /// A second calculator per latitude, made the same way, for the long ray tracing (visible sunrise, base level): the
    /// calculator holds its lock while it computes, so tracing on the shared one made every other zman of the place (the
    /// list drawn on the main thread) wait seconds for it.
    func tracer(for geo: GeoLocation) -> ROYSPACalculator {
        traces.lock.lock(); defer { traces.lock.unlock() }
        let key = traces.latitude(geo)
        if let c = traces.tracers[key] { return c }
        let c = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: atmosphereProvider,
                                            humidity: settings.humidity, seaSurfaceLayer: settings.seaSurfaceLayer)
        traces.tracers[key] = c
        return c
    }

    /// The calculator of the degree-based times' reference day, per latitude: in the place's monthly average air (`monthlyProvider`).
    func equinoxCalculator(for geo: GeoLocation) -> ROYSPACalculator {
        traces.lock.lock(); defer { traces.lock.unlock() }
        let key = traces.latitude(geo)
        if let c = traces.equinoxCalculators[key] { return c }
        let c = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: monthlyProvider,
                                            humidity: settings.humidity, seaSurfaceLayer: settings.seaSurfaceLayer)
        traces.equinoxCalculators[key] = c
        return c
    }

    private static func cached<T>(_ lock: NSLock, _ get: () -> T?, _ set: (T) -> Void, _ make: () -> T) -> T {
        lock.lock()
        if let v = get() { lock.unlock(); return v }
        lock.unlock()
        let v = make()
        lock.lock(); set(v); lock.unlock()
        return v
    }

    /// As `cached`, but a key another thread is making is waited for rather than made again (each is a long ray trace).
    private static func cachedOnce<T>(_ traces: Traces, _ key: String, _ get: () -> T?, _ set: (T) -> Void, _ make: () -> T) -> T {
        let lock = traces.lock
        lock.lock()
        while true {
            if let v = get() { lock.unlock(); return v }
            if !traces.making.contains(key) { break }
            lock.wait()
        }
        traces.making.insert(key)
        lock.unlock()
        let v = make()
        lock.lock(); set(v); traces.making.remove(key); lock.broadcast(); lock.unlock()
        return v
    }

    /// A visible sunrise (epoch ms) from memory, else the store (computed in an earlier launch from the same data), else made
    /// and stored. One that fails is made once more. Failing again it isn't stored, so that a later launch tries again; the NaN kept in
    /// memory meanwhile keeps the screens from trying over and over.
    func visibleSunrise(_ key: String, _ make: () throws -> Double) -> Double {
        Self.cachedOnce(traces, "visible|\(key)", { traces.visible[key] ?? stored(key) }, { traces.visible[key] = $0 }) {
            for attempt in 1...Self.visibleAttempts {
                do {
                    let ms = try make()
                    if let f = fingerprint { VisibleSunriseStore.shared?.put(key, fingerprint: f, ms: ms) }
                    return ms
                } catch {
                    AtmosphereGuard.report("visible sunrise failed (attempt \(attempt)): \(error)")
                }
            }
            return .nan
        }
    }

    /// How many times a visible sunrise whose calculation fails is tried.
    private static let visibleAttempts = 2

    private func stored(_ key: String) -> Double? {
        guard let f = fingerprint else { return nil }
        return VisibleSunriseStore.shared?.get(key, fingerprint: f)
    }
    func baseLevel(_ key: String, _ make: () -> SetBaseLevel?) -> SetBaseLevel? {
        Self.cachedOnce(traces, "base|\(key)", { traces.baseLevels[key] }, { traces.baseLevels[key] = $0 }, make)
    }
    func hazeDelay(_ key: String, _ make: () -> StarNightfall.HazeDelay) -> StarNightfall.HazeDelay {
        Self.cached(lock, { hazeDelays[key] }, { hazeDelays[key] = $0 }, make)
    }

    public static var defersMainThreadTraces = false
    /// Posted on the main thread each time one of the traces put off the main thread is done.
    public static let deferredTracesDidFinish = Notification.Name("ROYZmanimDeferredTracesDidFinish")
    private static let traceQueue = DispatchQueue(label: "ROYZmanimContext.traces", qos: .userInitiated)

    var defersTraces: Bool { Self.defersMainThreadTraces && Thread.isMainThread }

    func traceInBackground(_ key: String, _ trace: @escaping () -> Void) {
        traces.lock.lock()
        let started = traces.deferred.insert(key).inserted
        traces.lock.unlock()
        guard started else { return }
        Self.traceQueue.async { [traces] in
            trace()
            traces.lock.lock()
            traces.deferred.remove(key)
            traces.lock.unlock()
            // after each, so the shown day's visible sunrise doesn't wait for the next day's, which is computed after it
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.deferredTracesDidFinish, object: nil) }
        }
    }

    func hasBaseLevel(_ key: String) -> Bool {
        traces.lock.lock(); defer { traces.lock.unlock() }
        return traces.baseLevels.keys.contains(key)
    }

    func hasVisibleSunrise(_ key: String) -> Bool {
        traces.lock.lock(); defer { traces.lock.unlock() }
        if traces.visible[key] != nil { return true }
        guard let ms = stored(key) else { return false }
        traces.visible[key] = ms
        return true
    }
}
