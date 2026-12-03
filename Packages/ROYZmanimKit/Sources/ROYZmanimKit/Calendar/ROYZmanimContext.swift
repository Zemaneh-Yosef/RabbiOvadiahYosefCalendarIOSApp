// ROYZmanimContext.swift — what ROYZmanim.js keeps per ZemanimConfig: the place's refraction data, the settings, the
// shared calculator (per latitude) and the expensive per-day results (visible sunrise, base levels, haze delays, the
// equinox hours), shared by every calendar made from it (the website's WeakMaps keyed by config).

import Foundation
import KosherSwift

/// A place's refraction data and settings, with the caches every ``ROYZmanimCalendar`` built from it shares.
/// Thread-safe. Make a new one when the data change (as the website makes a new config); for other settings on the same
/// data use ``with(settings:)``, which keeps the ray traces.
public final class ROYZmanimContext: @unchecked Sendable {
    /// Actual air at sunrise / sunset; nil = the calculator's standard 34.48' refraction.
    public let atmosphereProvider: AtmosphereProvider?
    /// The terrain horizon set (visible sunrise, base level); nil = none.
    public let horizon: HorizonSet?
    /// Evening haze and light pollution (haze delay of Tzet Melakha); nil = none.
    public let haze: HazeData?
    public let settings: ROYZmanimSettings

    /// What depends only on the data and the refraction physics: kept by ``with(settings:)`` when that is unchanged.
    final class Traces: @unchecked Sendable {
        let lock = NSLock()
        var calculators: [String: ROYSPACalculator] = [:]
        var visible: [String: Double] = [:]
        var baseLevels: [String: SetBaseLevel?] = [:]
        var equinoxHours: [String: Double] = [:]
    }
    private let traces: Traces
    private let lock = NSLock()
    private var hazeDelays: [String: StarNightfall.HazeDelay] = [:]

    /// The data as loaded; a data switch that is off in `settings` drops that data.
    public init(settings: ROYZmanimSettings, atmosphereProvider: AtmosphereProvider? = nil, horizon: HorizonSet? = nil, haze: HazeData? = nil) {
        self.settings = settings
        self.atmosphereProvider = settings.weather ? atmosphereProvider : nil
        self.horizon = settings.terrain ? horizon : nil
        self.haze = settings.haze ? haze : nil
        traces = Traces()
    }

    private init(settings: ROYZmanimSettings, from other: ROYZmanimContext, traces: Traces) {
        self.settings = settings
        atmosphereProvider = settings.weather ? other.atmosphereProvider : nil
        horizon = settings.terrain ? other.horizon : nil
        haze = settings.haze ? other.haze : nil
        self.traces = traces
    }

    /// From a load (RefractionLoader.load).
    public convenience init(settings: ROYZmanimSettings, data: RefractionData) {
        self.init(settings: settings, atmosphereProvider: data.provider, horizon: data.horizon, haze: data.haze)
    }

    /// From what is stored (RefractionLoader.readCached), without network.
    public convenience init(settings: ROYZmanimSettings, cached: CachedRefraction?) {
        self.init(settings: settings, atmosphereProvider: cached?.provider, horizon: cached?.horizon, haze: cached?.haze)
    }

    /// No data at all: the website's standard-air times.
    public static func standard(_ settings: ROYZmanimSettings) -> ROYZmanimContext { ROYZmanimContext(settings: settings) }

    /// The same data with other settings. The ray traces already done are kept when the refraction physics is the same
    /// (data switches, humidity, sea surface, visible options). A data switch turned on finds no data here: load again.
    public func with(settings new: ROYZmanimSettings) -> ROYZmanimContext {
        let old = settings
        let samePhysics = new.weather == old.weather && new.terrain == old.terrain && new.humidity == old.humidity
            && new.seaSurfaceLayer == old.seaSurfaceLayer && new.visibleOptions == old.visibleOptions
        return ROYZmanimContext(settings: new, from: self, traces: samePhysics ? traces : Traces())
    }

    /// The horizon set has base candidates somewhere: the place has a base level (per day it may still have none for the
    /// Sun's direction, and that day counts as before).
    public var baseLevelAvailable: Bool {
        guard let h = horizon else { return false }
        return h.points.contains { p in [SolarEvent.sunrise, .sunset].contains { ev in (p.horizon(ev) ?? []).contains { $0.baseCandidates != nil } } }
    }

    /// The base level is used (the website's config.baseLevel): available, and elevation not explicitly turned off.
    public var usesBaseLevel: Bool { settings.elevationChoice != .userOff && baseLevelAvailable }

    /// The maintainers' elevation rule: the user's explicit choice wins; unset = on with a base level, else on in Israel only.
    public var resolvedUseElevation: Bool {
        switch settings.elevationChoice {
        case .userOn: return true
        case .userOff: return false
        case .unset: return baseLevelAvailable || settings.inIsrael
        }
    }

    // ── shared state ──

    /// ROYZmanim.js calculatorFor: one calculator per latitude (the Earth's radius depends on it).
    func calculator(for geo: GeoLocation) -> ROYSPACalculator {
        let key = JSFormat.toFixed(geo.getLatitude(), 6)
        traces.lock.lock(); defer { traces.lock.unlock() }
        if let c = traces.calculators[key] { return c }
        let c = ROYSPACalculator.forZemanim(geoLocation: geo, atmosphereProvider: atmosphereProvider,
                                            humidity: settings.humidity, seaSurfaceLayer: settings.seaSurfaceLayer)
        traces.calculators[key] = c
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

    func visibleSunrise(_ key: String, _ make: () -> Double) -> Double {
        Self.cached(traces.lock, { traces.visible[key] }, { traces.visible[key] = $0 }, make)
    }
    func baseLevel(_ key: String, _ make: () -> SetBaseLevel?) -> SetBaseLevel? {
        Self.cached(traces.lock, { traces.baseLevels[key] }, { traces.baseLevels[key] = $0 }, make)
    }
    func equinoxHour(_ key: String, _ make: () -> Double) -> Double {
        Self.cached(traces.lock, { traces.equinoxHours[key] }, { traces.equinoxHours[key] = $0 }, make)
    }
    func hazeDelay(_ key: String, _ make: () -> StarNightfall.HazeDelay) -> StarNightfall.HazeDelay {
        Self.cached(lock, { hazeDelays[key] }, { hazeDelays[key] = $0 }, make)
    }
    func hasVisibleSunrise(_ key: String) -> Bool { traces.lock.lock(); defer { traces.lock.unlock() }; return traces.visible[key] != nil }
}
