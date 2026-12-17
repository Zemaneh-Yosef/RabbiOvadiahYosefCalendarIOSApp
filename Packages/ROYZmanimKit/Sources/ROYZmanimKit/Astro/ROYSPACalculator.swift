// ROYSPACalculator.swift — the website's ROYSPACalculator (royzmanim-spa-corrections.js): KosherJava's SPA calculator
// with the ROYZmanim corrections (see the header of that file, items 1-15). On as on the website: 34.48' refraction,
// the physical (Sweer / ray-traced) elevation model, the WGS84 radius of curvature, ray-traced air from a provider,
// visible sunrise / sunset over a horizon, observers below sea level, the Sun's apparent place of item 11, real
// heights for elevated times (item 13), the base level (item 14) and the ramped inversion correction (item 15).
// Off as on the website: humidity, the sea surface layer, terrain image search, early sun images.
//
// KosherSwift's SPACalculator keeps its solar coordinates private, so the rise / set / noon solvers of the website's
// kosher-zmanim SPACalculator are ported here too (they run on this file's solar coordinates, as the website's do
// after it replaces solarCoords and equationOfTime on the prototype).
//
// Thread-safety: every public entry point takes the calculator's lock; one calculator may be shared.

import Foundation
import KosherSwift

public let ROY_REFRACTION_ARCMIN = 34.478885263888294
let INVERSION_SECONDS = 15.0
let JD_UNIX_EPOCH = 2440587.5

func linearRamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (x - a) / (b - a))) }

/// Julian day at 0h UT of a calendar date (Meeus ch. 7), as the website's julianDay0.
func julianDay0(_ y0: Int, _ m0: Int, _ d: Int) -> Double {
    var y = Double(y0), m = Double(m0)
    if m <= 2 { y -= 1; m += 12 }
    let a = floor(y / 100), b = 2 - a + floor(a / 4)
    return floor(365.25 * (y + 4716)) + floor(30.6001 * (m + 1)) + Double(d) + b - 1524.5
}

public extension PlainDate {
    init(_ d: LocalDate) { self.init(year: d.year, month: d.month, day: d.day) }
    var localDate: LocalDate { LocalDate(year: year, month: month, day: day) }
}

extension ProviderPlace {
    init(_ g: GeoLocation) { self.init(latitude: g.getLatitude(), longitude: g.getLongitude(), elevation: g.getElevation()) }
}

/// The eye's real height above sea level (and the ground's) when a GeoLocation cannot hold it (below sea level).
public struct ObserverHeight: Hashable, Sendable {
    public var heightM: Double?
    public var groundM: Double?
    /// The distance (m) from which the profile's floorM hold (the server's min_km; 1 km, its default, when not given).
    public var nearM: Double?
    public init(heightM: Double? = nil, groundM: Double? = nil, nearM: Double? = nil) {
        self.heightM = heightM; self.groundM = groundM; self.nearM = nearM
    }
}

/// The refraction of the air a date's visible sunrise / sunset is computed in (getRefractionFor).
public struct RefractionView {
    /// Where a body at a true altitude is seen.
    public let apparentOf: (Double) -> Double
    /// The true altitude seen at an apparent altitude.
    public let trueOf: (Double) -> Double
    /// The apparent elevation of terrain heightM (above sea level) at ground distance distM.
    public let elevationOf: (Double, Double) -> Double
    /// The air is the provider's for that date and event (else the default model).
    public let provided: Bool
    /// The Sun's apparent radius that date (deg), as the visible times use it.
    public let sunRadiusDeg: Double
    /// A server horizon point's apparent elevation exactly as the visible times reduce it (getHorizonThresholds): traced
    /// over the point's own floor, the highest of the point and its alternates, never below the sea horizon over that floor
    /// (the Android app's AirRefraction.ridgeOf).
    public let ridgeOf: (HorizonPoint) -> Double
}

/// getBaseLevel's answer.
public struct BaseLevel: Hashable, Sendable {
    /// The base: the height (m above sea level) of the level surface whose horizon is seen at the land's angle.
    public var baseM: Double
    /// The eye above it.
    public var aboveM: Double
    /// Distance (km) of the candidate seen highest.
    public var horizonKm: Double
    /// Its apparent elevation (deg).
    public var apparentDeg: Double
}

/// getBaseLevelFromSet's answer: BaseLevel for the person's own eye.
public struct SetBaseLevel: Hashable, Sendable {
    public var baseM: Double
    public var aboveM: Double
    /// The eye's height the base is measured from (the person's, or the nearest vantage point's below sea level).
    public var eyeM: Double
    public var horizonKm: Double
    public var apparentDeg: Double
    /// Distance (km) from the person to the vantage point whose candidates were used.
    public var fromKm: Double
}

/// A visible sunrise / sunset from one point of a horizon set.
public struct VisibleEvent: Hashable, Sendable {
    public var epochMs: Double
    public var lat: Double
    public var lon: Double
    public var height: Double
}

/// The horizon reduced to the true altitude the Sun must reach at each azimuth, traced as it is read (the website's
/// HorizonThresholds): a visible sunrise reads only the few azimuths the Sun crosses (about 4% of a profile), so only their
/// ridges, and the sea horizons over their floors, are traced. Each value is the one tracing the whole profile gives.
/// `azimuthDeg`: the points' azimuths, ascending. `appAt(k)` / `thrAt(k)`: the k-th point's apparent elevation and the true
/// altitude the Sun must reach there (deg). `lowerBound`: a true altitude no threshold is below, known without tracing a ridge.
/// `apparentDeg` / `thresholdDeg`: every point's (the first read traces the rest, and is kept). Safe to read from any thread:
/// the lazy state is guarded by the instance's own lock.
public final class HorizonThresholds: @unchecked Sendable {
    public let azimuthDeg: [Double]
    public let lowerBound: Double
    private let lock = NSLock()
    private let apparent: (Int) -> Double
    private let threshold: (Int) -> Double
    private var allApparent: [Double]?
    private var allThreshold: [Double]?

    /// `apparent` and `threshold` hold the lazy state they trace into; they are only ever called under this instance's lock
    /// (or before it is shared).
    init(azimuthDeg: [Double], lowerBound: Double, apparent: @escaping (Int) -> Double, threshold: @escaping (Int) -> Double) {
        self.azimuthDeg = azimuthDeg; self.lowerBound = lowerBound; self.apparent = apparent; self.threshold = threshold
    }

    public func appAt(_ k: Int) -> Double { lock.lock(); defer { lock.unlock() }; return apparent(k) }
    public func thrAt(_ k: Int) -> Double { lock.lock(); defer { lock.unlock() }; return threshold(k) }

    public var apparentDeg: [Double] {
        lock.lock(); defer { lock.unlock() }
        if let a = allApparent { return a }
        let a = azimuthDeg.indices.map(apparent)
        allApparent = a
        return a
    }

    public var thresholdDeg: [Double] {
        lock.lock(); defer { lock.unlock() }
        if let t = allThreshold { return t }
        let t = azimuthDeg.indices.map(threshold)
        allThreshold = t
        return t
    }
}

/// Math.max: NaN if either is NaN.
@inline(__always) func jsMax(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : max(a, b) }

/// How many consecutive points of a profile one ridge hint runs over (see computeThresholds; a choice).
private let RIDGE_RUN = 16

/// The refraction tables built, shared by the calculator's threshold views; its own lock, held only while a table is built or
/// looked up, so it can be used from any thread whatever lock the caller holds.
final class RefractionTableStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = BoundedCache<String, ROYSPACalculator.RefractionTable>(limit: 64)
    func get(_ key: String, _ make: () -> ROYSPACalculator.RefractionTable) -> ROYSPACalculator.RefractionTable {
        lock.lock(); defer { lock.unlock() }
        return cache.get(key, make)
    }
}

/// The three sunrises (or sunsets) of a date, epoch ms (NaN where there is none).
public struct SunTimes: Hashable, Sendable {
    public var seaLevel: Double
    public var elevated: Double
    public var visible: Double
}

open class ROYSPACalculator: SPACalculator {
    public enum ElevationModel: String, Sendable { case physical, kosherjava }

    private let lock = NSRecursiveLock()
    private var elevationModel: ElevationModel = .physical
    private var solarRadiusScale = 1.0
    private var atmosphereProvider: AtmosphereProvider? = nil
    private var event: SolarEvent? = nil
    private var geo: GeoLocation? = nil
    private var horizonCache = BoundedCache<String, (dip: Double, refr: Double)>(limit: 256)
    private let refrTableStore = RefractionTableStore()
    private var thresholdCache = BoundedCache<ThresholdKey, HorizonThresholds>(limit: 64)
    private var seaSurfaceLayer = false
    private var humidity = false
    private var terrainRays = true
    private var parallelCores = ProcessInfo.processInfo.activeProcessorCount
    private var terrainImages: TerrainImageSearch = .off
    private var earlySunImages = false
    private var inversionRamp = true
    private var realHeights = true
    private var adjusting = false
    private let sun = SolarCoordinates()
    private var lastNoon: (jdDay: Double, lonWest: Double, dt: DeltaTSettings, declNoon: Double, eot: Double)? = nil
    private var resultCache: [(date: LocalDate, values: [ResultKey: Double])] = []

    struct RefractionTable { let a: [Double]; let refr: [Double]; let rough: [Bool] }

    private struct ThresholdKey: Hashable {
        let profile: [HorizonPoint]; let atmKey: String; let scale: Double; let ho: Double; let floorM: Double; let base: Double; let nearM: Double; let R: Double
        let terrainRays: Bool; let images: String; let early: Bool
    }

    private struct ResultKey: Hashable {
        let lat: Double, lon: Double, elevation: Double, hSunrise: Double, hSunset: Double, zenith: Double
        let adjust: Bool, event: SolarEvent, air: AtmosphereSpec?, airKeyed: Bool
    }

    // MARK: Construction and settings

    public required init() {
        super.init()
        setRefraction(refraction: ROY_REFRACTION_ARCMIN / 60)
    }

    /// - Parameters: refractionArcmin the horizon refraction without a provider (default 34.4789');
    ///   elevationModel 'physical' (default) or 'kosherjava'.
    public convenience init(refractionArcmin: Double = ROY_REFRACTION_ARCMIN, elevationModel: ElevationModel = .physical) {
        self.init()
        setRefraction(refraction: refractionArcmin / 60)
        self.elevationModel = elevationModel
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// The media the current calculation uses, held until it ends: elsewhere they are held weakly, and one dropped mid-way is
    /// built again with empty tables. nil outside a calculation. Under `lock`.
    private var held: [ObjectIdentifier: Medium]? = nil

    /// `body` under the lock, holding the media it uses until it ends (only the outermost call: a vantage set's points add to it).
    private func calculation<T>(_ body: () -> T) -> T {
        locked {
            if held != nil { return body() }
            held = [:]
            defer { held = nil }
            return body()
        }
    }

    open override func clearResultCache() {
        super.clearResultCache()
        lock.lock(); resultCache = []; lock.unlock()
    }

    open override func getCalculatorName() -> String { super.getCalculatorName() + " (ROYZmanim corrections)" }

    open func setHumidity(_ on: Bool) { locked { humidity = on }; clearResultCache() }
    open func getHumidity() -> Bool { locked { humidity } }
    open func setTerrainRayTracing(_ on: Bool) { locked { terrainRays = on }; clearResultCache() }
    /// The cores a visible sunrise's rays are shared out among (1: this thread only; the result is the same).
    open var parallelism: Int {
        get { locked { parallelCores } }
        set { locked { parallelCores = max(1, newValue) } }
    }
    open func setEarlySunImages(_ on: Bool) { locked { earlySunImages = on }; clearResultCache() }
    open func setTerrainImageSearch(_ mode: TerrainImageSearch) { locked { terrainImages = mode }; clearResultCache() }
    open func setInversionRamp(_ on: Bool) { locked { inversionRamp = on }; clearResultCache() }
    open func setSeaSurfaceLayer(_ on: Bool) { locked { seaSurfaceLayer = on }; clearResultCache() }
    open func setRefractionAtRealHeights(_ on: Bool) { locked { realHeights = on }; clearResultCache() }
    open func setElevationModel(_ model: ElevationModel) { locked { elevationModel = model }; clearResultCache() }

    /// The per-latitude Earth radius (radius of curvature, east-west by default). Call when the location changes.
    open func configureForLocation(_ geoLocation: GeoLocation, azimuthDeg: Double = 90) {
        setEarthRadius(earthRadius: earthRadiusAtLatitude(geoLocation.getLatitude(), azimuthDeg))
    }

    /// The actual air at sunrise / sunset instead of the 34.48' average (item 6); nil to remove.
    open func setAtmosphereProvider(_ provider: AtmosphereProvider?) { locked { atmosphereProvider = provider }; clearResultCache() }
    open func getAtmosphereProvider() -> AtmosphereProvider? { locked { atmosphereProvider } }

    /// A solar radius other than the table's 696,000 km basis, e.g. 695700; nil = the table.
    open func setSolarRadiusKm(_ km: Double?) { locked { solarRadiusScale = km.map { $0 / 696000 } ?? 1 }; clearResultCache() }

    open override func getApparentSolarRadius(localDate: LocalDate?) -> Double {
        super.getApparentSolarRadius(localDate: localDate) * solarRadiusScale
    }

    open override func setApplyDeltaT(applyDeltaT: Bool) { super.setApplyDeltaT(applyDeltaT: applyDeltaT); clearResultCache() }
    open override func setDeltaTOverride(deltaTSeconds: Double?) { super.setDeltaTOverride(deltaTSeconds: deltaTSeconds); clearResultCache() }

    override open func copyState(to copy: AstronomicalCalculator) {
        super.copyState(to: copy)
        guard let c = copy as? ROYSPACalculator else { return }
        lock.lock(); defer { lock.unlock() }
        c.elevationModel = elevationModel; c.solarRadiusScale = solarRadiusScale; c.atmosphereProvider = atmosphereProvider
        c.seaSurfaceLayer = seaSurfaceLayer; c.humidity = humidity; c.terrainRays = terrainRays; c.terrainImages = terrainImages
        c.earlySunImages = earlySunImages; c.inversionRamp = inversionRamp; c.realHeights = realHeights
    }

    var deltaTSettings: DeltaTSettings { DeltaTSettings(apply: isApplyDeltaT(), override: getDeltaTOverride()) }

    // MARK: The Sun's place (item 11)

    /// [RA, declination, true obliquity, apparent Greenwich sidereal time (deg), distance (AU), apparent longitude].
    public func solarCoords(_ julianDayUT: Double) -> [Double] { locked { sun.coords(deltaTSettings, julianDayUT) } }

    /// Equation of time in minutes.
    public func equationOfTime(_ julianDayUT: Double) -> Double { locked { sun.equationOfTime(deltaTSettings, julianDayUT) } }

    /// SPA's topocentric reduction: [true elevation, observed (SPA-refracted) elevation, azimuth] (deg).
    public func topocentric(_ jd: Double, _ latitude: Double, _ longitude: Double, _ elevationMeters: Double) -> [Double] {
        locked {
            let sc = sun.coords(deltaTSettings, jd)
            let alpha = sc[0], delta = sc[1], nu = sc[3], radius = sc[4]
            var h = (nu + longitude - alpha).truncatingRemainder(dividingBy: 360.0)
            h = (h + 360).truncatingRemainder(dividingBy: 360)
            let xi = 8.794 / (3600.0 * radius)
            let u = atan(0.99664719 * Self.tanD(latitude))
            let x = cos(u) + (elevationMeters / 6378140.0) * Self.cosD(latitude)
            let y = 0.99664719 * sin(u) + (elevationMeters / 6378140.0) * Self.sinD(latitude)
            let deltaAlpha = Self.toDeg(atan2(-x * Self.sinD(xi) * Self.sinD(h), Self.cosD(delta) - x * Self.sinD(xi) * Self.cosD(h)))
            let deltaPrime = Self.toDeg(atan2((Self.sinD(delta) - y * Self.sinD(xi)) * Self.cosD(deltaAlpha),
                                              Self.cosD(delta) - x * Self.sinD(xi) * Self.cosD(h)))
            let hPrime = h - deltaAlpha
            let e0 = Self.asinD(Self.sinD(latitude) * Self.sinD(deltaPrime) + Self.cosD(latitude) * Self.cosD(deltaPrime) * Self.cosD(hPrime))
            let e = e0 + refractionCorrection(e0)
            let gamma = Self.toDeg(atan2(Self.sinD(hPrime), Self.cosD(hPrime) * Self.sinD(latitude) - Self.tanD(deltaPrime) * Self.cosD(latitude)))
            var azimuth = (gamma + 180.0).truncatingRemainder(dividingBy: 360.0)
            azimuth = (azimuth + 360).truncatingRemainder(dividingBy: 360)
            return [e0, e, azimuth]
        }
    }

    @inline(__always) static func toRad(_ d: Double) -> Double { d * 0.017453292519943295 }
    @inline(__always) static func toDeg(_ r: Double) -> Double { r * 57.29577951308232 }
    @inline(__always) static func sinD(_ a: Double) -> Double { sin(toRad(a)) }
    @inline(__always) static func cosD(_ a: Double) -> Double { cos(toRad(a)) }
    @inline(__always) static func tanD(_ a: Double) -> Double { tan(toRad(a)) }
    @inline(__always) static func asinD(_ a: Double) -> Double { toDeg(asin(a)) }
    @inline(__always) static func acosD(_ a: Double) -> Double { toDeg(acos(a)) }

    private func refractionCorrection(_ trueElevation: Double) -> Double {
        let atmosRefract = getRefraction()
        let sunRadius = getSolarRadius()
        if trueElevation < -1.0 * (sunRadius + atmosRefract) { return 0.0 }
        return (getPressure() / 1010.0) * (283.0 / (273.0 + getTemperature()))
            * 1.02 / (60.0 * Self.tanD(trueElevation + 10.3 / (trueElevation + 5.11)))
    }

    private func topocentricTrueZenith(_ jd: Double, _ lat: Double, _ lon: Double, _ elev: Double) -> Double {
        90.0 - topocentric(jd, lat, lon, elev)[0]
    }

    /// Topocentric true (unrefracted) altitude and azimuth of the Sun's centre (_sunTrue).
    func sunTrue(_ jd: Double, _ g: GeoLocation) -> (Double, Double) {
        let t = topocentric(jd, g.getLatitude(), g.getLongitude(), g.getElevation())
        return (t[0], t[2])
    }

    // MARK: SPA rise / set / noon (the website's kosher-zmanim SPACalculator, on these coordinates)

    static func julianDay(_ d: LocalDate) -> Double {
        var year = d.year, month = d.month
        if month <= 2 { year -= 1; month += 12 }
        let a = Double(Int(Double(year) / 100))   // Math.trunc
        let b = 2 - a + Double(Int(a / 4))
        return floor(365.25 * Double(year + 4716)) + floor(30.6001 * Double(month + 1)) + Double(d.day) + b - 1524.5
    }

    private func noonSolution(_ jdDay: Double, _ lonWest: Double) -> (declNoon: Double, eot: Double) {
        let dt = deltaTSettings
        if let c = lastNoon, c.jdDay == jdDay, c.lonWest == lonWest, c.dt == dt { return (c.declNoon, c.eot) }
        let noonMin = solveNoonMidnight(jdDay, lonWest, noon: true)
        let declNoon = sun.coords(dt, jdDay + noonMin / 1440.0)[1]
        let eot = sun.equationOfTime(dt, jdDay + noonMin / 1440.0)
        lastNoon = (jdDay, lonWest, dt, declNoon, eot)
        return (declNoon, eot)
    }

    private func solveNoonMidnight(_ julianDay: Double, _ lonWest: Double, noon: Bool) -> Double {
        let lonEast = -lonWest
        let target = noon ? 0.0 : 180.0
        var dayFraction = (noon ? 0.5 : 1.0) - lonEast / 360.0
        for _ in 0..<3 {
            let sc = sun.coords(deltaTSettings, julianDay + dayFraction)
            let alpha = sc[0], nu = sc[3]
            let hourAngle = ((nu + lonEast - alpha - target).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
            dayFraction -= hourAngle / 360.0
        }
        return dayFraction * 1440.0
    }

    static let GUARD_MIN_SLOPE = 0.02
    static let GUARD_TOLERANCE_MINUTES = 0.5 / 60000.0
    static let MAX_ZENITH_RESIDUAL = 1e-4
    static let GRAZING_MIN_SLOPE = 0.02
    static let TIME_TOLERANCE = 1.0 / 3600.0 / 1000.0
    static let ROUNDING_ERROR = 1e-8

    static func riseSetWindow(_ longitude: Double, _ sunrise: Bool) -> (Double, Double) {
        let startHours = (sunrise ? -6.0 : 6.0) - longitude / 15.0
        return (startHours * 60.0, (startHours + 24.0) * 60.0)
    }

    private func secant(_ jdDay: Double, _ lat: Double, _ lon: Double, _ elev: Double, _ z: Double, _ guess: Double,
                        _ stats: inout (Double, Double)) -> Double {
        var t0 = guess, t1 = guess + 0.5
        var f0 = topocentricTrueZenith(jdDay + t0 / 1440.0, lat, lon, elev) - z
        var f1 = topocentricTrueZenith(jdDay + t1 / 1440.0, lat, lon, elev) - z
        var minSlope = Double.greatestFiniteMagnitude
        var lastSlope = (f1 - f0) / (t1 - t0)
        var i = 0
        while i < 12 && abs(f1) > 1e-9 {
            let denom = f1 - f0
            if denom == 0 { break }
            lastSlope = denom / (t1 - t0)
            minSlope = min(minSlope, abs(lastSlope))
            let t2 = t1 - f1 * (t1 - t0) / denom
            t0 = t1; f0 = f1; t1 = t2
            f1 = topocentricTrueZenith(jdDay + t1 / 1440.0, lat, lon, elev) - z
            i += 1
        }
        stats.0 = abs(f1) > 1e-6 ? 0 : min(minSlope, abs(lastSlope))
        stats.1 = lastSlope
        return t1
    }

    private func solveRiseSet(_ d: LocalDate, _ g: GeoLocation, _ z: Double, sunrise: Bool) -> Double {
        let jdDay = Self.julianDay(d)
        let lonWest = -g.getLongitude(), lat = g.getLatitude(), lon = g.getLongitude(), elev = g.getElevation()
        let noon = noonSolution(jdDay, lonWest)
        let cosH0 = (Self.cosD(z) - Self.sinD(lat) * Self.sinD(noon.declNoon)) / (Self.cosD(lat) * Self.cosD(noon.declNoon))
        if cosH0 < -1.0 || cosH0 > 1.0 { return bracketRiseSet(jdDay, lat, lon, elev, z, sunrise) }
        let h0 = Self.acosD(cosH0)
        let signed = sunrise ? h0 : -h0
        let guess = 720 + 4 * (lonWest - signed) - noon.eot
        var stats = (0.0, 0.0)
        let ti = secant(jdDay, lat, lon, elev, z, guess, &stats)
        let w = Self.riseSetWindow(lon, sunrise)
        let fastIn = sunrise ? ti > w.0 && ti <= w.1 : ti >= w.0 && ti < w.1
        if fastIn && ti.isFinite && stats.0 >= Self.GUARD_MIN_SLOPE {
            let exactResidual = topocentricTrueZenith(jdDay + ti / 1440.0, lat, lon, elev) - z
            if abs(exactResidual / stats.1) <= Self.GUARD_TOLERANCE_MINUTES { return ti }
        }
        var t0 = guess, t1 = guess + 0.5
        var f0 = topocentricTrueZenith(jdDay + t0 / 1440.0, lat, lon, elev) - z
        var f1 = topocentricTrueZenith(jdDay + t1 / 1440.0, lat, lon, elev) - z
        var minSlope = abs((f1 - f0) / (t1 - t0))
        var i = 0
        while i < 12 && abs(f1) > 1e-9 {
            let denom = f1 - f0
            if denom == 0 { break }
            minSlope = min(minSlope, abs(denom / (t1 - t0)))
            let t2 = t1 - f1 * (t1 - t0) / denom
            t0 = t1; f0 = f1; t1 = t2
            f1 = topocentricTrueZenith(jdDay + t1 / 1440.0, lat, lon, elev) - z
            i += 1
        }
        let inWindow = sunrise ? t1 > w.0 && t1 <= w.1 : t1 >= w.0 && t1 < w.1
        if inWindow && abs(f1) <= Self.MAX_ZENITH_RESIDUAL && minSlope >= Self.GRAZING_MIN_SLOPE { return t1 }
        return bracketRiseSet(jdDay, lat, lon, elev, z, sunrise)
    }

    private func bracketRiseSet(_ jdDay: Double, _ lat: Double, _ lon: Double, _ elev: Double, _ z: Double, _ sunrise: Bool) -> Double {
        let w = Self.riseSetWindow(lon, sunrise)
        let startHours = w.0 / 60.0
        let hours = (w.1 - w.0) / 60.0
        let direction = sunrise ? 1.0 : -1.0
        let horizon = sin(Self.toRad(90.0 - z))
        let curvature = 0.1 * abs(cos(Self.toRad(lat))) + 0.0001
        let f: (Double) -> Double = { t in
            direction * (sin(Self.toRad(self.topocentric(jdDay + (startHours + t) / 24.0, lat, lon, elev)[0])) - horizon)
        }
        let search = CrossingSearch(f, curvature)
        let b = search.value(hours)
        var crossing = search.find(0.0, hours, search.value(0.0), b)
        if crossing.isNaN && b == 0.0 {
            if search.value(max(0.0, hours - Self.TIME_TOLERANCE)) < 0.0 && search.value(hours + Self.TIME_TOLERANCE) > 0.0 { crossing = hours }
        }
        return crossing.isNaN ? .nan : (startHours + crossing) * 60.0
    }

    private struct CrossingSearch {
        let f: (Double) -> Double
        let curvature: Double
        init(_ f: @escaping (Double) -> Double, _ curvature: Double) { self.f = f; self.curvature = curvature }
        func value(_ t: Double) -> Double { f(t) }

        func find(_ start: Double, _ end: Double, _ a: Double, _ b: Double) -> Double {
            let width = end - start
            let slope = (b - a) / width
            let slopeError = curvature * width / 2.0 + 2.0 * ROYSPACalculator.ROUNDING_ERROR / width
            if slope + slopeError <= 0.0
                || ((a > 0.0) == (b > 0.0) && min(abs(a), abs(b)) > curvature * width * width / 8.0 + ROYSPACalculator.ROUNDING_ERROR) {
                return .nan
            }
            if a < 0.0 && b >= 0.0 && slope > slopeError { return refine(start, end, a, b) }
            if width <= ROYSPACalculator.TIME_TOLERANCE { return a < 0.0 && b > 0.0 ? end : .nan }
            var middle = start + width / 2.0
            var m = value(middle)
            if m == 0.0 && (a != 0.0 || b != 0.0) {
                middle += min(ROYSPACalculator.TIME_TOLERANCE, width / 4.0)
                m = value(middle)
            }
            let left = find(start, middle, a, m)
            return left.isNaN ? find(middle, end, m, b) : left
        }

        func refine(_ s0: Double, _ e0: Double, _ a0: Double, _ b0: Double) -> Double {
            var start = s0, end = e0, a = a0, b = b0
            let scale = 0.2 / (end - start)
            var maxWidth = ROYSPACalculator.TIME_TOLERANCE
            while maxWidth < end - start { maxWidth *= 2.0 }
            while end - start > ROYSPACalculator.TIME_TOLERANCE {
                let width = end - start
                let middle = start + width / 2.0
                let interpolated = a == b ? middle : start - a * width / (b - a)
                let towardsMiddle = middle - interpolated
                let mag = min(scale * width * width, abs(towardsMiddle))
                let truncated = interpolated + (towardsMiddle.sign == .minus ? -abs(mag) : abs(mag))
                let radius = max(0.0, maxWidth - width / 2.0)
                let trial = middle + max(-radius, min(radius, truncated - middle))
                let v = value(trial)
                if v > 0.0 { end = trial; b = v } else { start = trial; a = v }
                maxWidth /= 2.0
            }
            return end
        }
    }

    private func utcSunRiseSet(_ d: LocalDate, _ g: GeoLocation, _ zenith: Double, _ adjust: Bool, sunrise: Bool) -> Double {
        var elevation = 0.0
        if adjust { elevation = sunrise ? g.getSunriseElevation() : g.getSunsetElevation() }
        let z = adjustZenith(zenith: zenith, elevation: elevation, localDate: d)
        var riseSet = solveRiseSet(d, g, z, sunrise: sunrise)
        if riseSet.isNaN { return .nan }
        riseSet = riseSet / 60
        return (riseSet.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
    }

    open override func getUTCSunrise(localDate: LocalDate, geoLocation: GeoLocation, zenith: Double, adjustForElevation: Bool) -> Double {
        withEvent(.sunrise, geoLocation, adjustForElevation) { utcSunRiseSet(localDate, geoLocation, zenith, adjustForElevation, sunrise: true) }
    }

    open override func getUTCSunset(localDate: LocalDate, geoLocation: GeoLocation, zenith: Double, adjustForElevation: Bool) -> Double {
        withEvent(.sunset, geoLocation, adjustForElevation) { utcSunRiseSet(localDate, geoLocation, zenith, adjustForElevation, sunrise: false) }
    }

    open override func getUTCNoon(localDate: LocalDate, geoLocation: GeoLocation) -> Double {
        locked {
            let noon = solveNoonMidnight(Self.julianDay(localDate), -geoLocation.getLongitude(), noon: true) / 60
            return (noon.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        }
    }

    open override func getUTCMidnight(localDate: LocalDate, geoLocation: GeoLocation) -> Double {
        locked {
            let m = solveNoonMidnight(Self.julianDay(localDate), -geoLocation.getLongitude(), noon: false) / 60
            return (m.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        }
    }

    open override func getTimeAtAzimuth(localDate: LocalDate, geoLocation: GeoLocation, azimuth targetAzimuth: Double) -> Double {
        if targetAzimuth != 90.0 && targetAzimuth != 270.0 { return .nan }
        return locked {
            let julianDay = Self.julianDay(localDate)
            let solarNoonBase = 0.5 - (geoLocation.getLongitude() / 360.0)
            var dateTime = solarNoonBase + ((targetAzimuth == 90.0) ? 0.25 : 0.75)
            for _ in 0..<4 {
                let jd = julianDay + dateTime
                let decl = sun.coords(deltaTSettings, jd)[1]
                let ratio = Self.tanD(decl) / Self.tanD(geoLocation.getLatitude())
                if ratio.isNaN || ratio > 1.0 || ratio < -1.0 { return .nan }
                let offset = ((targetAzimuth == 90.0) ? -1.0 : 1.0) * (Self.acosD(ratio) / 360.0)
                dateTime = solarNoonBase + offset - (sun.equationOfTime(deltaTSettings, jd) / 1440.0)
            }
            let timeUTC = dateTime * 24.0
            return (timeUTC.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        }
    }

    /// Julian day of an epoch-ms instant, as kosher-zmanim's julianDayFromInstant (date at 0h + h/m/s fractions).
    static func julianDay(epochMs ms: Double) -> Double {
        let dayMs = 86400000.0
        let day = floor(ms / dayMs)
        let rem = ms - day * dayMs
        let msInt = Int64(rem.rounded(.down))
        let hour = Double(msInt / 3600000), minute = Double((msInt / 60000) % 60), second = Double((msInt / 1000) % 60)
        let milli = Double(msInt % 1000)
        let subMs = rem - Double(msInt)   // below a millisecond (as nanoseconds in Temporal)
        let fractionalDay = (hour + (minute + (second + (milli * 1_000_000 + subMs * 1_000_000) / 1_000_000_000.0) / 60.0) / 60.0) / 24.0
        return day + JD_UNIX_EPOCH + fractionalDay
    }

    open override func getSolarElevation(date: Date, geoLocation: GeoLocation) -> Double {
        let jd = Self.julianDay(epochMs: (date.timeIntervalSince1970 * 1000).rounded())
        return topocentric(jd, geoLocation.getLatitude(), geoLocation.getLongitude(), geoLocation.getElevation())[1]
    }

    open override func getSolarAzimuth(date: Date, geoLocation: GeoLocation) -> Double {
        let jd = Self.julianDay(epochMs: (date.timeIntervalSince1970 * 1000).rounded())
        return topocentric(jd, geoLocation.getLatitude(), geoLocation.getLongitude(), geoLocation.getElevation())[2]
    }

    /// The Sun's topocentric azimuth (deg) at an epoch-ms instant (what the calendar passes to getBaseLevelFromSet).
    public func solarAzimuth(epochMs: Double, geoLocation: GeoLocation) -> Double {
        topocentric(Self.julianDay(epochMs: epochMs), geoLocation.getLatitude(), geoLocation.getLongitude(), geoLocation.getElevation())[2]
    }

    // MARK: Result cache (item 12): keyed also by the air the provider gives

    open override func getCachedUTCSunrise(localDate: LocalDate, geoLocation: GeoLocation, zenith: Double, adjustForElevation: Bool) -> Double {
        cachedRiseSet(localDate, geoLocation, zenith, adjustForElevation, .sunrise)
    }

    open override func getCachedUTCSunset(localDate: LocalDate, geoLocation: GeoLocation, zenith: Double, adjustForElevation: Bool) -> Double {
        cachedRiseSet(localDate, geoLocation, zenith, adjustForElevation, .sunset)
    }

    private func cachedRiseSet(_ d: LocalDate, _ g: GeoLocation, _ zenith: Double, _ adjust: Bool, _ ev: SolarEvent) -> Double {
        let compute = { ev == .sunrise
            ? self.getUTCSunrise(localDate: d, geoLocation: g, zenith: zenith, adjustForElevation: adjust)
            : self.getUTCSunset(localDate: d, geoLocation: g, zenith: zenith, adjustForElevation: adjust) }
        if !isUseResultCache() { return compute() }
        return locked {
            let airKeyed = zenith == 90 && elevationModel != .kosherjava && atmosphereProvider != nil
            let air = airKeyed ? atmosphereProvider!.atmosphere(on: PlainDate(d), event: ev, at: ProviderPlace(g)) : nil
            let key = ResultKey(lat: g.getLatitude(), lon: g.getLongitude(), elevation: g.getElevation(), hSunrise: g.getHorizonElevationAtSunrise(),
                                hSunset: g.getHorizonElevationAtSunset(), zenith: zenith, adjust: adjust, event: ev, air: air, airKeyed: airKeyed)
            if let i = resultCache.firstIndex(where: { $0.date == d }), let v = resultCache[i].values[key] { return v }
            let v = compute()
            if let i = resultCache.firstIndex(where: { $0.date == d }) { resultCache[i].values[key] = v }
            else {
                resultCache.insert((d, [key: v]), at: 0)
                if resultCache.count > 3 { resultCache.removeLast() }
            }
            return v
        }
    }

    private func withEvent<T>(_ ev: SolarEvent, _ g: GeoLocation, _ adj: Bool, _ fn: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        let prevE = event, prevG = geo, prevA = adjusting
        event = ev; geo = g; adjusting = adj
        defer { event = prevE; geo = prevG; adjusting = prevA }
        return fn()
    }

    // MARK: Atmosphere and horizon depression

    /// The medium for an event, or nil when the default (34.48' + Sweer) model applies.
    func atmosphereFor(_ d: LocalDate?, _ ev: SolarEvent?, _ g: GeoLocation?, _ heightM: Double) -> Medium? {
        checkedAir(d, ev, g).map { atmosphereFromSpec(heightM, $0, surfaceLayer: seaSurfaceLayer, humidity: humidity, latitudeDeg: g?.getLatitude() ?? .nan) }
    }

    /// The provider's air for the event, if it passes the checks; nil: the default model.
    private func checkedAir(_ d: LocalDate?, _ ev: SolarEvent?, _ g: GeoLocation?) -> AtmosphereSpec? {
        guard let provider = atmosphereProvider, let d = d, let ev = ev else { return nil }
        let place = g.map(ProviderPlace.init)
        let pd = PlainDate(d)
        let spec = provider.atmosphere(on: pd, event: ev, at: place)
        let problem = AtmosphereGuard.specProblem(spec) ?? spec.flatMap { AtmosphereGuard.anomalyProblem($0, month: pd.month, place: place) }
        if let problem = problem { AtmosphereGuard.report("\(pd) \(ev.rawValue): \(problem)"); return nil }
        return spec
    }

    private func rayTracedHorizon(_ atm: Medium, _ heightM: Double, _ floorM: Double = 0) -> (dip: Double, refr: Double) {
        let R = getEarthRadius() * 1000
        return horizonCache.get("\(atm.key)|\(heightM)|\(floorM)|\(R)") {
            let dip = -atm.seaHorizon(heightM, R, floorM)
            return (dip, atm.refraction(heightM, -dip + (heightM > floorM ? 1e-7 : 0), R, floorM))
        }
    }

    private func isa0Refraction(_ isa: Medium, _ R: Double) -> Double {
        horizonCache.get("isa0|\(R)") { (0, isa.refraction(0, 0, R, 0)) }.refr
    }

    /// Observed dip (deg) of the sea horizon for an observer that high above it.
    public func getObservedDip(_ elevationMeters: Double) -> Double {
        sweerHorizon(elevationMeters, 0, getEarthRadius() * 1000).dipDeg
    }

    /// Total depression (deg) of the horizon below the geometric horizon, without the solar radius.
    public func getHorizonDepression(_ elevationMeters: Double, _ atmosphere: Medium? = nil) -> Double {
        locked {
            let h0 = max(0, elevationMeters)
            if let atmosphere = atmosphere {
                let r = rayTracedHorizon(atmosphere, h0)
                let total = r.dip + r.refr
                if total.isFinite { return total }
            }
            let h = sweerHorizon(h0, 0, getEarthRadius() * 1000)
            return h.dipDeg + getRefraction() * h.refractionRatio
        }
    }

    open override func adjustZenith(zenith: Double, elevation: Double, localDate: LocalDate?) -> Double {
        if zenith != 90 || elevationModel == .kosherjava {
            return super.adjustZenith(zenith: zenith, elevation: elevation, localDate: localDate)
        }
        return locked {
            let radius = isUseApparentSolarRadius() ? getApparentSolarRadius(localDate: localDate) : getSolarRadius()
            let heightM = elevation.isFinite ? max(0, elevation) : 0
            let eyeElevation = geo?.getElevation() ?? .nan
            let eyeM = eyeElevation.isFinite ? max(0, eyeElevation, heightM) : heightM
            let atm = atmosphereFor(localDate, event, geo, eyeM)
            var depression = Double.nan
            if realHeights && adjusting && eyeM > heightM {
                let baseM = eyeM - heightM
                if let atm = atm {
                    let r = rayTracedHorizon(atm, eyeM, baseM)
                    depression = r.dip + r.refr
                }
                if !depression.isFinite {
                    let isa = atmosphereFromSpec(0, nil)
                    let R = getEarthRadius() * 1000
                    let scale = getRefraction() / isa0Refraction(isa, R)
                    let real = rayTracedHorizon(isa, eyeM, baseM), sea = rayTracedHorizon(isa, heightM, 0)
                    depression = getHorizonDepression(heightM, nil) + (real.dip - sea.dip) + scale * (real.refr - sea.refr)
                }
            } else {
                depression = getHorizonDepression(heightM, atm)
            }
            return zenith + radius + depression
        }
    }

    // MARK: Sunrises / sunsets in epoch ms

    /// The date whose noon by longitude is this place's civil noon on `date` (KosherJava's antimeridian adjustment).
    /// As KosherJava's getAntimeridianAdjustment(Instant), the zone's offset is the one in force at the start of `date`,
    /// so Samoa's dates before its 2011 switch across the date line keep their own day.
    func solarDate(_ d: LocalDate, _ g: GeoLocation) -> LocalDate {
        let tz = g.getTimeZone()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = cal.date(from: DateComponents(year: d.year, month: d.month, day: d.day)).map { cal.startOfDay(for: $0) }
        let offsetMs = Double(start.map { tz.secondsFromGMT(for: $0) } ?? tz.secondsFromGMT()) * 1000
        let localHoursOffset = (g.getLongitude() * 4 * 60_000 - offsetMs).rounded(.towardZero) / 3_600_000
        let k = localHoursOffset >= 20 ? 1 : localHoursOffset <= -20 ? -1 : 0
        return k == 0 ? d : LocalDate(epochDay: d.epochDay + k)
    }

    /// UTC hours (modulo 24) to epoch ms on the right day for this place.
    func utcToEpochMs(_ d: LocalDate, _ g: GeoLocation, _ hours: Double, _ ev: SolarEvent) -> Double {
        if !hours.isFinite { return .nan }
        let jd0 = julianDay0(d.year, d.month, d.day)
        let noon = jd0 + 0.5 - g.getLongitude() / 360
        let target = noon + (ev == .sunrise ? -0.25 : 0.25)
        var jd = jd0 + hours / 24
        while jd - target > 0.5 { jd -= 1 }
        while target - jd > 0.5 { jd += 1 }
        return (jd - JD_UNIX_EPOCH) * 86400000
    }

    /// The three sunrises of a date (sea level, elevated, visible over the horizon when one is given).
    public func getSunrises(_ date: LocalDate, _ g: GeoLocation, horizon: HorizonSet? = nil, profile: [HorizonPoint]? = nil,
                            options: VisibleOptions = VisibleOptions()) -> SunTimes {
        locked {
            let d = solarDate(date, g)
            return SunTimes(
                seaLevel: utcToEpochMs(d, g, getUTCSunrise(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: false), .sunrise),
                elevated: utcToEpochMs(d, g, getUTCSunrise(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true), .sunrise),
                visible: horizon.map { getVisibleSunrise(date, g, $0, options) } ?? profile.map { getVisibleSunrise(date, g, $0, options) } ?? .nan)
        }
    }

    /// The three sunsets of a date (see getSunrises).
    public func getSunsets(_ date: LocalDate, _ g: GeoLocation, horizon: HorizonSet? = nil, profile: [HorizonPoint]? = nil,
                           options: VisibleOptions = VisibleOptions()) -> SunTimes {
        locked {
            let d = solarDate(date, g)
            return SunTimes(
                seaLevel: utcToEpochMs(d, g, getUTCSunset(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: false), .sunset),
                elevated: utcToEpochMs(d, g, getUTCSunset(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true), .sunset),
                visible: horizon.map { getVisibleSunset(date, g, $0, options) } ?? profile.map { getVisibleSunset(date, g, $0, options) } ?? .nan)
        }
    }

    // MARK: Visible sunrise / sunset (item 7)

    /// Visible sunrise (epoch ms, NaN if not seen) over a horizon set: the earliest among a vantage set's points.
    public func getVisibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ options: VisibleOptions = VisibleOptions()) -> Double {
        calculation { fromSet(date, g, set, .sunrise, options).first?.epochMs ?? .nan }
    }

    /// Visible sunrise over a plain profile for this observer.
    public func getVisibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ options: VisibleOptions = VisibleOptions()) -> Double {
        calculation { visibleEvent(date, g, profile, .sunrise, options, ObserverHeight(heightM: options.observerHeightM)) }
    }

    /// Visible sunset over a horizon set: the latest among a vantage set's points.
    public func getVisibleSunset(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ options: VisibleOptions = VisibleOptions()) -> Double {
        calculation { fromSet(date, g, set, .sunset, options).first?.epochMs ?? .nan }
    }

    /// Visible sunset over a plain profile.
    public func getVisibleSunset(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ options: VisibleOptions = VisibleOptions()) -> Double {
        calculation { visibleEvent(date, g, profile, .sunset, options, ObserverHeight(heightM: options.observerHeightM)) }
    }

    /// The visible event from every relevant point of a set, best first.
    public func getVisibleEvents(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, _ options: VisibleOptions = VisibleOptions()) -> [VisibleEvent] {
        calculation { fromSet(date, g, set, ev, options) }
    }

    private func fromSet(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, _ options: VisibleOptions) -> [VisibleEvent] {
        precondition(!set.points.isEmpty, "Not a horizon profile or HorizonSet")
        func pointGeo(_ p: HorizonSetPoint) -> GeoLocation {
            GeoLocation(locationName: g.getLocationName(), latitude: p.lat, longitude: p.lon, elevation: max(0, p.height), timeZone: g.getTimeZone())
        }
        var opts = options
        opts.maxGapDeg = options.maxGapDeg ?? 0.5
        var pts = set.points.filter { !($0.horizon(ev) ?? []).isEmpty }
        if set.mode == "vantage" && pts.count > 1 {
            let provider = atmosphereProvider
            atmosphereProvider = nil
            let d = solarDate(date, g)
            let t = utcToEpochMs(d, g, ev == .sunrise ? getUTCSunrise(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true)
                                 : getUTCSunset(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true), ev)
            atmosphereProvider = provider
            if t.isFinite {
                let R = getEarthRadius() * 1000
                var top = -Double.infinity
                for p in pts {
                    for e in p.horizon(ev)! {
                        if let dk = e.distanceKm { top = nanPropagatingMax(top, geometricElevation(p.height, e.heightM ?? .nan, dk * 1000, R)) }
                    }
                }
                let dir = ev == .sunrise ? 1.0 : -1.0, jd0 = t / 86400000 + JD_UNIX_EPOCH
                var span = (Double.infinity, -Double.infinity)
                for k in 0...90 {
                    let (alt, az) = sunTrue(jd0 + dir * Double(k) * 2 / 1440, g)
                    let a = k == 0 ? az : span.0 == .infinity ? az : az + 360 * ((span.0 - az) / 360).rounded()
                    span.0 = min(span.0, a); span.1 = max(span.1, a)
                    if alt > top + 1 { break }
                }
                let near = pts.filter { p in
                    (p.wins?[ev.rawValue] ?? []).contains { win in
                        guard win.count >= 2 else { return false }
                        let lo = win[0], hi = win[1]
                        let w = ((hi - lo).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) + 6
                        let from = lo - 3
                        let inside: (Double) -> Bool = { a in ((a - from).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) <= w }
                        return inside(span.0) || inside(span.1) || ((from - span.0).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) <= span.1 - span.0
                    }
                }
                if !near.isEmpty { pts = near }
            }
        }
        var out: [VisibleEvent] = []
        var minKm = 1.0
        if case .object(let o)? = set.params, case .number(let v)? = o["minKm"] { minKm = v }
        for p in pts {
            let ms = visibleEvent(date, pointGeo(p), p.horizon(ev)!, ev, opts, ObserverHeight(heightM: p.height, groundM: p.ground, nearM: minKm * 1000))
            if ms.isFinite { out.append(VisibleEvent(epochMs: ms, lat: p.lat, lon: p.lon, height: p.height)) }
        }
        // Array.prototype.sort is stable
        out = out.enumerated().sorted { x, y in
            let c = ev == .sunrise ? x.element.epochMs - y.element.epochMs : y.element.epochMs - x.element.epochMs
            return c != 0 ? c < 0 : x.offset < y.offset
        }.map { $0.element }
        return out
    }

    /// The profile reduced to the true altitude the Sun must reach at each azimuth.
    public func getHorizonThresholds(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ ev: SolarEvent,
                                     _ observer: ObserverHeight = ObserverHeight()) -> HorizonThresholds {
        let th = locked { horizonThresholds(date, g, profile, ev, observer) }
        // every point traced here, so that drawing with them (HorizonScene, on the main thread) never traces
        _ = th.apparentDeg; _ = th.thresholdDeg
        return th
    }

    /// The refraction in the air the visible sunrise / sunset of a date is computed with, for an observer.
    public func getRefractionFor(_ date: LocalDate, _ g: GeoLocation, _ ev: SolarEvent, _ observer: ObserverHeight = ObserverHeight()) -> RefractionView {
        lock.lock(); defer { lock.unlock() }
        let ho = (observer.heightM?.isFinite ?? false) ? observer.heightM! : max(0, g.getElevation())
        let floorM = ho < 0 ? min((observer.groundM?.isFinite ?? false) ? observer.groundM! : ho, ho) : 0
        let R = getEarthRadius() * 1000
        let provided = atmosphereFor(date, ev, g, ho)
        let atm = provided ?? atmosphereFromSpec(ho, nil)
        let scale = provided != nil ? 1 : getRefraction() / isa0Refraction(atm, R)
        let seaAlt = atm.seaHorizon(ho, R, floorM)
        let table = refractionTable(atm, ho, R, seaAlt, seaAlt + 5, floorM)
        let A = table.a, tab = table.refr, N = A.count
        final class Above { var m: [Double: Double] = [:] }
        let above = Above()
        let lk = lock
        let refr: (Double) -> Double = { a in
            lk.lock(); defer { lk.unlock() }
            if a <= A[0] { return scale * tab[0] }
            if a >= A[N - 1] {
                let k = (a * 100).rounded()
                if let v = above.m[k] { return scale * v }
                let v = atm.refraction(ho, k / 100, R, floorM)
                above.m[k] = v
                return scale * v
            }
            var i = 0, j = N - 1
            while j - i > 1 { let m = (i + j) >> 1; if A[m] <= a { i = m } else { j = m } }
            let f = (a - A[i]) / (A[j] - A[i]), v = tab[i] + (tab[j] - tab[i]) * f
            return scale * (v.isFinite ? v : atm.refraction(ho, a, R, floorM))
        }
        let trueOf: (Double) -> Double = { a in a - refr(a) }
        let terrainRays = self.terrainRays, images = self.terrainImages
        // a floor's NearFloor, as computeThresholds has it: the surface the view's own floor is within nearM of the eye
        let nearM = (observer.nearM?.isFinite ?? false) ? observer.nearM! : 1000
        let nearFor: (Double) -> NearFloor? = { fl in nearM > 0 && fl > floorM ? NearFloor(m: nearM, floorM: floorM) : nil }
        let elevationOver: (Double, Double, Double) -> Double = { fl, heightM, distM in
            terrainRays
                ? terrainElevation(atm, ho, heightM, distM, R, fl, images, nearFor(fl))
                : geometricElevation(ho, heightM, distM, R) + terrestrialRefraction(atm, ho, heightM,
                    hypot(distM, (R + heightM) * cos(distM / R) - (R + ho)))
        }
        final class SeaOver { var m: [Double: Double] = [:] }
        let seaOver = SeaOver()
        let nanMax: (Double, Double) -> Double = { a, b in a.isNaN || b.isNaN ? .nan : max(a, b) }
        return RefractionView(
            apparentOf: { t in
                var a = t + refr(t)
                for _ in 0..<6 { a += t - trueOf(a) }
                return a
            },
            trueOf: trueOf,
            elevationOf: { heightM, distM in
                lk.lock(); defer { lk.unlock() }
                return elevationOver(floorM, heightM, distM)
            },
            provided: provided != nil,
            sunRadiusDeg: getApparentSolarRadius(localDate: date),
            ridgeOf: { p in
                // as computeThresholds reduces a point
                lk.lock(); defer { lk.unlock() }
                if let el = p.elevationDeg { return nanMax(el, seaAlt) }
                let fl = (p.floorM?.isFinite ?? false) ? p.floorM! : floorM
                let sea: Double
                if let v = seaOver.m[fl] { sea = v } else { sea = atm.seaHorizon(ho, R, fl, nearFor(fl)); seaOver.m[fl] = sea }
                var a = elevationOver(fl, p.heightM ?? .nan, (p.distanceKm ?? .nan) * 1000)
                for alt in p.alternates ?? [] where alt.count >= 2 { a = nanMax(a, elevationOver(fl, alt[1], alt[0] * 1000)) }
                return nanMax(a, sea)
            })
    }

    // MARK: Base level (item 14)

    /// The base level of an elevated sunrise / sunset from the server's candidates ([distance km, height m]).
    public func getBaseLevel(_ date: LocalDate, _ g: GeoLocation, _ candidates: [[Double]], _ ev: SolarEvent,
                             _ observer: ObserverHeight = ObserverHeight()) -> BaseLevel? {
        lock.lock(); defer { lock.unlock() }
        if candidates.isEmpty { return nil }
        let ho = (observer.heightM?.isFinite ?? false) ? observer.heightM! : g.getElevation()
        let refr = getRefractionFor(date, g, ev, ObserverHeight(heightM: ho, groundM: observer.groundM))
        var best = -Double.infinity, at = Double.nan, atZ = Double.nan
        for c in candidates where c.count >= 2 {
            let e = refr.elevationOf(c[1], c[0] * 1000)
            if e > best { best = e; at = c[0]; atZ = c[1] }
        }
        if !best.isFinite { return nil }
        if best >= 0 { return BaseLevel(baseM: ho, aboveM: 0, horizonKm: at, apparentDeg: best) }
        let R = getEarthRadius() * 1000
        let atm = atmosphereFor(date, ev, g, ho) ?? atmosphereFromSpec(ho, nil)
        let seen: (Double) -> Double = { b in atm.seaHorizon(ho, R, b) }
        var lo = candidates.map { $0.count >= 2 ? $0[1] : .nan }.min() ?? .nan, hi = ho
        var step = 50.0
        while seen(lo) > best && step < 40000 { lo -= step; step *= 2 }
        while hi - lo > 0.05 {
            let m = (lo + hi) / 2
            if seen(m) > best { hi = m } else { lo = m }
        }
        var baseM = (lo + hi) / 2
        if baseM < atZ && atZ - baseM < 1 { baseM = atZ }
        return BaseLevel(baseM: baseM, aboveM: ho - baseM, horizonKm: at, apparentDeg: best)
    }

    /// getBaseLevel for a horizon set from the server, for the person's own place and height (geoLocation's elevation is
    /// the eye): the candidates of the set's point nearest the place with an entry within 1 deg of the Sun's azimuth.
    /// nil when no point has candidates there (the caller counts as before).
    public func getBaseLevelFromSet(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, azimuthDeg: Double) -> SetBaseLevel? {
        lock.lock(); defer { lock.unlock() }
        let lat = g.getLatitude(), lon = g.getLongitude()
        let kx = cos(lat * Double.pi / 180)
        var entry: HorizonPoint? = nil, point: HorizonSetPoint? = nil
        var nearest = Double.infinity
        for p in set.points {
            var e: HorizonPoint? = nil
            var gap = 1.0
            for q in p.horizon(ev) ?? [] {
                if q.baseCandidates == nil { continue }
                let gg = abs(((q.azimuthDeg - azimuthDeg).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
                if gg <= gap { gap = gg; e = q }
            }
            guard let found = e else { continue }
            let km = hypot((p.lat - lat) * 111.19, (p.lon - lon) * 111.19 * kx)
            if km < nearest { nearest = km; entry = found; point = p }
        }
        guard let entry = entry, let point = point else { return nil }
        let spot = GeoLocation(locationName: "base", latitude: point.lat, longitude: point.lon, elevation: max(0, point.height), timeZone: g.getTimeZone())
        guard let b = getBaseLevel(date, spot, entry.baseCandidates!, ev, ObserverHeight(heightM: point.height, groundM: point.ground)) else { return nil }
        let eyeM = g.getElevation() <= 0 && point.height < 0 ? point.height : g.getElevation()
        return SetBaseLevel(baseM: b.baseM, aboveM: max(0, eyeM - b.baseM), eyeM: eyeM, horizonKm: b.horizonKm, apparentDeg: b.apparentDeg, fromKm: nearest)
    }

    // MARK: Thresholds and the refraction table

    private func horizonThresholds(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ ev: SolarEvent, _ observer: ObserverHeight) -> HorizonThresholds {
        let ho = (observer.heightM?.isFinite ?? false) ? observer.heightM! : max(0, g.getElevation())
        var floorM = 0.0
        if ho < 0 {
            floorM = min((observer.groundM?.isFinite ?? false) ? observer.groundM! : ho, ho)
            for p in profile { if let h = p.heightM, h.isFinite { floorM = min(floorM, h) } }
        }
        let floors = profile.compactMap { $0.floorM }.filter { $0.isFinite }
        let base = floorM
        if floors.count == profile.count { floorM = min(ho < 0 ? floorM : .infinity, floors.min() ?? .infinity) }
        let nearM = floors.isEmpty ? 0 : ((observer.nearM?.isFinite ?? false) ? observer.nearM! : 1000)
        let R = getEarthRadius() * 1000
        let spec = checkedAir(date, ev, g)
        // built again from the same air (the same answers) by the cached thresholds if it was dropped
        let surfaceLayer = seaSurfaceLayer, humidity = self.humidity, lat = g.getLatitude()
        let remake: () -> Medium = { spec.map { atmosphereFromSpec(ho, $0, surfaceLayer: surfaceLayer, humidity: humidity, latitudeDeg: lat) } ?? atmosphereFromSpec(ho, nil) }
        let provided: Medium? = spec != nil ? remake() : nil
        let atm = provided ?? atmosphereFromSpec(ho, nil)
        if held != nil { held![ObjectIdentifier(atm)] = atm }
        let scale = provided != nil ? 1 : getRefraction() / isa0Refraction(atm, R)
        let key = ThresholdKey(profile: profile, atmKey: atm.key, scale: scale, ho: ho, floorM: floorM, base: base, nearM: nearM, R: R,
                               terrainRays: terrainRays, images: terrainImages.rawValue, early: earlySunImages)
        return thresholdCache.get(key) { computeThresholds(profile, atm, remake, ho, floorM, R, scale, base, nearM) }
    }

    private func computeThresholds(_ profile: [HorizonPoint], _ atm: Medium, _ remake: @escaping () -> Medium, _ ho: Double, _ floorM: Double,
                                   _ R: Double, _ scale: Double, _ base: Double, _ nearM: Double) -> HorizonThresholds {
        // The lazy state lives in the closures below and not in the calculator (which caches the result): nothing here may hold
        // `self`.
        // Those closures outlive this call, so they hold the medium (a megabyte or more, with its siblings' copies for the other
        // cores) only weakly, as PathMediumCache does, and get it again (the cache's recent ones, else built again) if it was
        // dropped: held strongly, the cache's thresholds kept every one (Android 2b9b187). A 1D air (no path) is small and kept,
        // so it is never rebuilt on every read; only a path medium (supportsHeightAt) is weak.
        let kept: Medium? = atm.supportsHeightAt ? nil : atm
        weak var weakAtm = atm
        func air() -> Medium { kept ?? weakAtm ?? remake() }
        let terrainRays = self.terrainRays, images = self.terrainImages, earlySunImages = self.earlySunImages
        let store = refrTableStore, cores = parallelCores
        // a floor's NearFloor: the base surface within nearM, where the floor is higher
        func nearFor(_ fl: Double) -> NearFloor? { nearM > 0 && fl > base ? NearFloor(m: nearM, floorM: base) : nil }
        let near = nearFor(floorM)
        let seaAlt = air().seaHorizon(ho, R, floorM, near)
        func floorOf(_ p: HorizonPoint) -> Double { (p.floorM?.isFinite ?? false) ? p.floorM! : floorM }
        // the water (or level ground) horizon over a floor, per floor height
        var seaAlts: [Double: Double] = [floorM: seaAlt]
        func seaAltOver(_ fl: Double) -> Double {
            if let v = seaAlts[fl] { return v }
            let v = air().seaHorizon(ho, R, fl, nearFor(fl))
            seaAlts[fl] = v
            return v
        }
        let n = profile.count
        precondition(n >= 2, "Horizon profile needs at least two points")
        /// a point's azimuth in [0, 360)
        func azOf(_ i: Int) -> Double { (profile[i].azimuthDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
        // the points by azimuth (equal azimuths keep the profile's order)
        let order = (0..<n).sorted { x, y in let ax = azOf(x), ay = azOf(y); return ax != ay ? ax < ay : x < y }
        // each point's apparent elevation (the sea horizon over its floor where that is higher), NaN until traced
        var apps = [Double](repeating: .nan, count: n)
        // Ridges are traced a run of RIDGE_RUN points (in the profile's order) at a time: each ridge's search starts from its
        // neighbour's correction (terrainElevation), reset at the start of every run, so a point's value is the same whichever
        // of its run's points was asked for first (and however the runs are shared out among cores)
        func traceRun(_ r: Int) {
            let hint = RidgeHint()
            for i in (r * RIDGE_RUN)..<min(n, (r + 1) * RIDGE_RUN) {
                let p = profile[i]
                var app: Double, sea = seaAlt
                if let el = p.elevationDeg {
                    app = el
                } else {
                    // this direction's own floor (the server's floorM), else the one for the whole horizon
                    let fl = floorOf(p)
                    sea = seaAltOver(fl)
                    let elevation: (Double, Double, Bool) -> Double = { hm, dm, main in
                        terrainRays
                            ? terrainElevation(air(), ho, hm, dm, R, fl, images, nearFor(fl), main ? hint : nil)
                            : geometricElevation(ho, hm, dm, R) + terrestrialRefraction(air(), ho, hm, hypot(dm, (R + hm) * cos(dm / R) - (R + ho)))
                    }
                    app = elevation(p.heightM ?? .nan, (p.distanceKm ?? .nan) * 1000, true)
                    for alt in p.alternates ?? [] where alt.count >= 2 { app = jsMax(app, elevation(alt[1], alt[0] * 1000, false)) }
                }
                apps[i] = jsMax(app, sea)
            }
        }
        /// the k-th point by azimuth's apparent elevation
        func appAt(_ k: Int) -> Double {
            let i = order[k]
            if apps[i].isNaN { traceRun(i / RIDGE_RUN) }
            return apps[i]
        }

        // The refraction table, built as high as the points read so far need (a degree more, so that it seldom has to be built
        // again; a choice). Its nodes are the same however high it goes, and a point is always at least 0.5 deg below its top,
        // so the interpolation between them gives the same value too.
        var table: RefractionTable? = nil
        var tableTop = -Double.infinity
        func tableFor(_ app: Double) -> RefractionTable {
            if table == nil || app > tableTop {
                tableTop = jsMax(app, tableTop) + 1
                table = ROYSPACalculator.refractionTable(store, air(), ho, R, seaAlt, tableTop, floorM, near, cores: cores)
            }
            return table!
        }
        func refrAt(_ a: Double) -> Double {
            let tb = tableFor(a), A = tb.a, tab = tb.refr, N = tab.count
            var i = 0, j = N - 1
            if a <= A[0] { j = 1 }
            else if a >= A[N - 1] { i = N - 2 }
            else { while j - i > 1 { let k = (i + j) >> 1; if A[k] <= a { i = k } else { j = k } } }
            i = min(i, N - 2)
            if tb.rough[i] { return scale * air().refraction(ho, a, R, floorM, near) }
            func slope(_ k: Int) -> Double {
                if k <= 0 { return (tab[1] - tab[0]) / (A[1] - A[0]) }
                if k >= N - 1 { return (tab[N - 1] - tab[N - 2]) / (A[N - 1] - A[N - 2]) }
                let h0 = A[k] - A[k - 1], h1 = A[k + 1] - A[k]
                return ((tab[k] - tab[k - 1]) / h0 * h1 + (tab[k + 1] - tab[k]) / h1 * h0) / (h0 + h1)
            }
            let h = A[i + 1] - A[i], t = (a - A[i]) / h, t2 = t * t, t3 = t2 * t
            let v = (2 * t3 - 3 * t2 + 1) * tab[i] + (t3 - 2 * t2 + t) * h * slope(i)
                + (-2 * t3 + 3 * t2) * tab[i + 1] + (t3 - t2) * h * slope(i + 1)
            return scale * (v.isFinite ? v : air().refraction(ho, a, R, floorM, near))
        }
        let azimuthDeg = order.map(azOf)
        let thrAt: (Int) -> Double
        let lowerBound: Double
        if earlySunImages {
            // the lowest true altitude a ray at or above each table node reaches: it needs the table as high as the highest
            // point, so every point is traced first, as before
            for k in 0..<n { _ = appAt(k) }
            let maxApp = apps.reduce(-Double.infinity, jsMax)
            let tb = ROYSPACalculator.refractionTable(store, air(), ho, R, seaAlt, maxApp, floorM, near, cores: cores)
            table = tb
            tableTop = maxApp
            let A = tb.a, tab = tb.refr, N = tab.count
            var lowestAbove = [Double](repeating: .infinity, count: N + 1)
            var k = N - 1
            while k >= 0 { lowestAbove[k] = min(lowestAbove[k + 1], tab[k].isFinite ? A[k] - scale * tab[k] : .infinity); k -= 1 }
            let thr: [Double] = (0..<n).map { k in
                let app = appAt(k), t = app - refrAt(app)
                var j = 0
                while j < N && A[j] <= app { j += 1 }
                return min(t, lowestAbove[j])
            }
            thrAt = { thr[$0] }
            lowerBound = thr.reduce(Double.infinity) { $0.isNaN || $1.isNaN ? .nan : min($0, $1) }
        } else {
            var thr = [Double](repeating: .nan, count: n)
            thrAt = { k in
                if thr[k].isNaN { let app = appAt(k); thr[k] = app - refrAt(app) }
                return thr[k]
            }
            // every point is at or above the sea horizon over the lowest floor (seaAlt), so its threshold is at or above that
            // horizon's (the true altitude climbs with the apparent one)
            lowerBound = seaAlt - refrAt(seaAlt)
        }
        return HorizonThresholds(azimuthDeg: azimuthDeg, lowerBound: lowerBound, apparent: appAt, threshold: thrAt)
    }

    /// Math.max: NaN if either is NaN.
    @inline(__always) func nanPropagatingMax(_ a: Double, _ b: Double) -> Double { jsMax(a, b) }

    private func refractionTable(_ atm: Medium, _ ho: Double, _ R: Double, _ seaAlt: Double, _ maxApp: Double, _ floorM: Double, _ near: NearFloor? = nil) -> RefractionTable {
        ROYSPACalculator.refractionTable(refrTableStore, atm, ho, R, seaAlt, maxApp, floorM, near, cores: parallelCores)
    }

    /// The refraction at apparent altitudes from the sea horizon up to maxApp + 0.5 deg: a node every 0.1 deg, and the gaps in
    /// the first degree halved (at most 5 times) until the refraction is linear across them. Its rays are shared out among
    /// `cores` cores (Android 8b9a3a2), each with its own copy of the air (Medium.sibling): the same table as on one.
    private static func refractionTable(_ store: RefractionTableStore, _ atm: Medium, _ ho: Double, _ R: Double, _ seaAlt: Double, _ maxApp: Double, _ floorM: Double, _ near: NearFloor? = nil, cores: Int) -> RefractionTable {
        let step = 0.1
        let top = jsMax(maxApp, seaAlt) + 0.5
        let n = Int(ceil((top - seaAlt) / step)) + 1
        return store.get("\(atm.key)|\(ho)|\(R)|\(n)|\(floorM)|\(near.map { "\($0.m)" } ?? "nil")|\(near.map { "\($0.floorM)" } ?? "nil")") {
            // Every node, and the refinement of every gap between two, is a ray of its own: shared out among the cores
            let nodes: [(Double, Double)] = onCores(n, atm, cores) { m, i in
                let a = i == 0 && (ho > floorM || near != nil) ? seaAlt + 1e-7 : seaAlt + Double(i) * step
                return (a, m.refraction(ho, a, R, floorM, near))
            }
            // The gaps near the sea horizon are halved until the refraction is linear across them (at most 5 times). Each round
            // halves all the gaps still open at once, so the rays of a round (most in a few gaps, the ones nearest the horizon)
            // are shared out among the cores too. The same table as halving them one gap at a time, depth first.
            struct Gap { var p: (Double, Double); var q: (Double, Double); var depth: Int; var mid: (Double, Double)? = nil; var rough = false; var done = false }
            func gap(_ p: (Double, Double), _ q: (Double, Double), _ depth: Int) -> Gap { Gap(p: p, q: q, depth: depth, done: !(p.0 < seaAlt + 1)) }
            var gaps: [Gap] = n >= 2 ? (0..<(n - 1)).map { gap(nodes[$0], nodes[$0 + 1], 0) } : []
            while true {
                let open = gaps.filter { !$0.done }
                if open.isEmpty { break }
                let mids: [(Double, Double)] = onCores(open.count, atm, cores) { m, i in
                    let am = (open[i].p.0 + open[i].q.0) / 2
                    return (am, m.refraction(ho, am, R, floorM, near))
                }
                var next: [Gap] = []
                next.reserveCapacity(gaps.count + open.count)
                var k = 0
                for var g in gaps {
                    if g.done { next.append(g); continue }
                    let m = mids[k]; k += 1
                    let lin = (g.p.1 + g.q.1) / 2
                    if abs(m.1 - lin) <= 1e-4 {
                        g.done = true; next.append(g)
                    } else if g.depth < 5 {
                        next.append(gap(g.p, m, g.depth + 1))
                        next.append(gap(m, g.q, g.depth + 1))
                    } else {
                        g.mid = m; g.rough = true; g.done = true; next.append(g)
                    }
                }
                gaps = next
            }
            var out: [(Double, Double)] = [nodes[0]]
            var rough: [Int] = []
            for g in gaps {
                if g.rough, let m = g.mid { rough.append(out.count - 1); out.append(m); rough.append(out.count - 1) }
                out.append(g.q)
            }
            var flags = [Bool](repeating: false, count: out.count)
            for i in rough { flags[i] = true }
            return RefractionTable(a: out.map { $0.0 }, refr: out.map { $0.1 }, rough: flags)
        }
    }

    /// `work` for 0..<n, shared out in contiguous runs among up to `cores` cores, each run with its own copy of `atm`
    /// (Medium.sibling); on this thread with `atm` itself when the medium has no copies, or for one item. The results in order,
    /// the same either way.
    private static func onCores<T>(_ n: Int, _ atm: Medium, _ cores: Int, _ work: (Medium, Int) -> T) -> [T] {
        let k = n < 2 || atm.sibling(1) == nil ? 1 : min(n, min(cores, ProcessInfo.processInfo.activeProcessorCount))
        if k <= 1 { return (0..<n).map { work(atm, $0) } }
        let results = CoreResults<T>(n)
        withoutActuallyEscaping(work) { work in
            DispatchQueue.concurrentPerform(iterations: k) { c in
                let m = atm.sibling(c)!
                let r = (n * c / k)..<(n * (c + 1) / k)
                results.put(r, r.map { work(m, $0) })
            }
        }
        return results.all
    }

    /// The cores' results, put in from the Dispatch threads.
    private final class CoreResults<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T?]
        init(_ n: Int) { items = [T?](repeating: nil, count: n) }
        func put(_ at: Range<Int>, _ v: [T]) { lock.lock(); for (j, i) in at.enumerated() { items[i] = v[j] }; lock.unlock() }
        var all: [T] { lock.lock(); defer { lock.unlock() }; return items.map { $0! } }
    }

    // MARK: The visible event

    private func visibleEvent(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ ev: SolarEvent,
                              _ options: VisibleOptions, _ observer: ObserverHeight) -> Double {
        let th = horizonThresholds(date, g, profile, ev, observer)
        let sd = getApparentSolarRadius(localDate: date)
        let limb = options.limb ?? "any"
        precondition(["any", "top", "bottom", "full"].contains(limb), "Unknown limb option '\(limb)'")
        let single: Double? = limb == "top" ? Double.pi / 2 : limb == "bottom" ? -Double.pi / 2 : nil
        let nLimb = single != nil ? 1 : options.limbPoints ?? 24
        let all = limb == "full"
        let fine = (options.stepSeconds ?? 10) / 86400
        let az = th.azimuthDeg, n = az.count
        let maxGap = options.maxGapDeg ?? 10
        func thresholdAt(_ a0: Double) -> Double {
            let a = (a0.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            var lo: Int, hi: Int
            if a < az[0] || a >= az[n - 1] { lo = n - 1; hi = 0 }
            else {
                lo = 0; hi = n - 1
                while hi - lo > 1 { let m = (lo + hi) >> 1; if az[m] <= a { lo = m } else { hi = m } }
            }
            let gap = ((az[hi] - az[lo]).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            if gap == 0 { return nanPropagatingMax(th.thrAt(lo), th.thrAt(hi)) }
            if gap > maxGap { return .nan }
            let off = ((a - az[lo]).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            let tLo = th.thrAt(lo), tHi = th.thrAt(hi)
            return tLo + (tHi - tLo) * off / gap
        }
        var outside = false
        func visible(_ jd: Double) -> Bool {
            let (alt, azi) = sunTrue(jd, g)
            let c = max(cos(alt * DEG), 1e-6)
            for i in 0..<nLimb {
                let t = single ?? 2 * Double.pi * Double(i) / Double(nLimb)
                let lim = thresholdAt(azi + sd * cos(t) / c)
                if lim.isNaN { outside = true; if all { return false }; continue }
                let clear = alt + sd * sin(t) >= lim
                if clear && !all { return true }
                if !clear && all { return false }
            }
            return all
        }
        let sDate = solarDate(date, g)
        let jd0 = julianDay0(sDate.year, sDate.month, sDate.day)
        let approx = jd0 + 0.5 - g.getLongitude() / 360
        let nh = getUTCNoon(localDate: sDate, geoLocation: g) / 24
        var jdNoon = jd0 + nh
        for k in [-1.0, 1.0] where abs(jd0 + nh + k - approx) < abs(jdNoon - approx) { jdNoon = jd0 + nh + k }
        let dir = ev == .sunrise ? 1.0 : -1.0
        let minThr = th.lowerBound
        let coarse = 5.0 / 1440, margin = 1.5
        var jd = jdNoon - dir * 0.5
        if visible(jd) { return .nan }
        let stillBelow: (Double) -> Bool = { x in dir * (jdNoon - x) > 0 && self.sunTrue(x + dir * coarse, g).0 < minThr - sd - margin }
        var steps = [jd]
        while dir * (jdNoon - steps[steps.count - 1]) > 0 { steps.append(steps[steps.count - 1] + dir * coarse) }
        if stillBelow(steps[0]) {
            var lo = 0, hi = steps.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) >> 1
                if stillBelow(steps[mid]) { lo = mid } else { hi = mid }
            }
            jd = steps[hi]
        }
        var prev = jd
        jd = prev + dir * fine
        while dir * (jdNoon - jd) > 0 {
            if visible(jd) { break }
            prev = jd
            jd += dir * fine
        }
        if dir * (jdNoon - jd) <= 0 { return .nan }
        if outside && thresholdAt(sunTrue(jd, g).1).isNaN { return .nan }
        var a = prev, b = jd
        var i = 0
        while i < 30 && abs(b - a) * 86400 > 1e-3 {
            let m = (a + b) / 2
            if visible(m) { b = m } else { a = m }
            i += 1
        }
        var ms = (b - JD_UNIX_EPOCH) * 86400000
        if options.inversionCorrection == true && ev == .sunrise && !airIsPath(date, ev, g) {
            if inversionRamp { ms -= INVERSION_SECONDS * 1000 * inversionWeight(date, g, th, b) }
            else if inversionLikely(date, g, th, b) { ms -= INVERSION_SECONDS * 1000 }
        }
        return ms
    }

    /// Whether the air for this event is a forecast path profile the guardrails accept. A server climatology path
    /// (source "climatology-…", or a key "srv|climatology…" from data stored before specs carried their source) is not:
    /// a climatology lacks the shallow dawn inversion, so the correction applies to it (the website's _airIsPath).
    private func airIsPath(_ date: LocalDate, _ ev: SolarEvent, _ g: GeoLocation) -> Bool {
        guard let provider = atmosphereProvider else { return false }
        let pd = PlainDate(date), place = ProviderPlace(g)
        guard let spec = provider.atmosphere(on: pd, event: ev, at: place) else { return false }
        if spec.source?.hasPrefix("climatology") == true || spec.key?.hasPrefix("srv|climatology") == true { return false }
        return spec.isPath && AtmosphereGuard.specProblem(spec) == nil && AtmosphereGuard.anomalyProblem(spec, month: pd.month, place: place) == nil
    }

    private func inversionLikely(_ date: LocalDate, _ g: GeoLocation, _ th: HorizonThresholds, _ jd: Double) -> Bool {
        let night = nightHours(date, g)
        if !(night > 13) { return false }
        return horizonAtSun(g, th, jd) <= 0.01
    }

    private func inversionWeight(_ date: LocalDate, _ g: GeoLocation, _ th: HorizonThresholds, _ jd: Double) -> Double {
        let wNight = linearRamp(nightHours(date, g), 12.5, 13.5)
        if wNight == 0 { return 0 }
        return wNight * linearRamp(horizonAtSun(g, th, jd), 0.1, -0.1)
    }

    private func nightHours(_ date: LocalDate, _ g: GeoLocation) -> Double {
        let rise = getUTCSunrise(localDate: date, geoLocation: g, zenith: 90, adjustForElevation: false)
        let set = getUTCSunset(localDate: LocalDate(epochDay: date.epochDay - 1), geoLocation: g, zenith: 90, adjustForElevation: false)
        return ((rise - set).truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
    }

    private func horizonAtSun(_ g: GeoLocation, _ th: HorizonThresholds, _ jd: Double) -> Double {
        let az = sunTrue(jd, g).1
        var k = 0
        for i in 1..<th.azimuthDeg.count where abs(th.azimuthDeg[i] - az) < abs(th.azimuthDeg[k] - az) { k = i }
        return th.appAt(k)
    }
}
