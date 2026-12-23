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
    /// Distance (km) from the person to the vantage point whose candidates were used (0: the person's own place).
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
    /// What the values are traced with now: a core's own copy of the air (Medium.sibling) while a set's spots are shared out among
    /// the cores, nil otherwise. Set under the instance's lock.
    final class Core { var index: Int? = nil }
    private let core: Core
    private let lock = NSLock()
    private let lowest: () -> Double
    private let apparent: (Int) -> Double
    private let threshold: (Int) -> Double
    private let bound: (Int) -> Double
    private var allApparent: [Double]?
    private var allThreshold: [Double]?

    /// The closures hold the lazy state they trace into; they are only ever called under this instance's lock.
    init(azimuthDeg: [Double], core: Core, lowerBound: @escaping () -> Double, apparent: @escaping (Int) -> Double,
         threshold: @escaping (Int) -> Double, bound: @escaping (Int) -> Double) {
        self.azimuthDeg = azimuthDeg; self.core = core; self.lowest = lowerBound
        self.apparent = apparent; self.threshold = threshold; self.bound = bound
    }

    private func reading(_ on: Int?, _ body: () -> Double) -> Double {
        lock.lock(); defer { core.index = nil; lock.unlock() }
        core.index = on
        return body()
    }

    public var lowerBound: Double { lowerBound(on: nil) }
    public func appAt(_ k: Int) -> Double { reading(nil) { apparent(k) } }
    public func thrAt(_ k: Int) -> Double { thrAt(k, on: nil) }
    func lowerBound(on core: Int?) -> Double { reading(core, lowest) }
    func thrAt(_ k: Int, on core: Int?) -> Double { reading(core) { threshold(k) } }
    /// A true altitude the k-th threshold is not below, from the ridge's geometry alone (no ridge is traced).
    func boundAt(_ k: Int, on core: Int?) -> Double { reading(core) { bound(k) } }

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
/// Where the ray tracer's search for a ridge stops: within this of the target, m (secantElevation).
private let RAY_TOLERANCE_M = 0.01
/// How much lower (deg) a threshold interpolated in the refraction table is taken to be than one from a ray of its own, at most (the
/// website's THRESHOLD_SLACK_DEG): it decides only which points are traced.
private let THRESHOLD_SLACK_DEG = 0.01
/// How far (degrees) below the lowest true altitude found between two of a table's altitudes the lowest may be (leastToLevel): its
/// rough parts are halved until they are straight to within this, and the table is to 0.0001 elsewhere.
private let LEAST_SLACK_DEG = 0.001
/// How often a rough part of the refraction table is halved at most, looking for the lowest true altitude in it (leastToLevel):
/// from the table's finest, 0.1 / 2^6 degrees, to some 0.00001, far finer than a horizon's own accuracy.
private let ROUGH_HALVINGS = 7
/// How closely a visible sunrise / sunset is searched for, seconds.
private let SEARCH_TOLERANCE_S = 1e-3

/// The refraction tables, shared by the calculator's threshold views; its own lock, held only while one is looked up, so it can be
/// used from any thread whatever lock the caller holds.
final class RefractionTableStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = BoundedCache<String, RefractionLadder>(limit: 64)
    func ladder(_ airKey: String, _ ho: Double, _ R: Double, _ seaAlt: Double, _ floorM: Double, _ near: NearFloor?) -> RefractionLadder {
        let key = "\(airKey)|\(ho)|\(R)|\(floorM)|\(near.map { "\($0.m)" } ?? "nil")|\(near.map { "\($0.floorM)" } ?? "nil")"
        lock.lock(); defer { lock.unlock() }
        return cache.get(key) { RefractionLadder(ho, R, seaAlt, floorM, near) }
    }
}

/// Refraction versus apparent altitude from the sea horizon up: a node every 0.1 deg, the gaps between them refined near the
/// horizon. A gap is traced when an altitude in it or beside it is first asked for: a day's Sun crosses a narrow band of it, and
/// every gap's nodes are the same whichever others are traced. It holds no air (each caller passes its own), and its lock is not
/// held while tracing: two threads may trace the same gap, to the same values.
final class RefractionLadder: @unchecked Sendable {
    typealias Table = ROYSPACalculator.RefractionTable
    private typealias Node = (a: Double, refr: Double)
    private let ho: Double, R: Double, seaAlt: Double, floorM: Double, near: NearFloor?
    private let step = 0.1
    private let lock = NSLock()
    private var nodes: [Int: Node] = [:]
    /// gap g: from node g to node g + 1, its first node and those between them, and which of its parts are rough
    private var gaps: [Int: Table] = [:]
    /// gaps g - 1 to g + 1 in one table: what interpolating in g reads
    private var windows: [Int: Table] = [:]

    init(_ ho: Double, _ R: Double, _ seaAlt: Double, _ floorM: Double, _ near: NearFloor?) {
        self.ho = ho; self.R = R; self.seaAlt = seaAlt; self.floorM = floorM; self.near = near
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func altitude(_ i: Int) -> Double { i == 0 && (ho > floorM || near != nil) ? seaAlt + 1e-7 : seaAlt + Double(i) * step }

    /// The part of the table that interpolation at `a` uses.
    func around(_ a: Double, _ air: () -> Medium, cores: Int) -> Table {
        var g = max(0, Int(floor((a - seaAlt) / step)))
        while altitude(g + 1) <= a { g += 1 }
        while g > 0 && altitude(g) > a { g -= 1 }
        if let w = locked({ windows[g] }) { return w }
        let w = table(max(0, g - 1), g + 1, air(), cores)
        locked { windows[g] = w }
        return w
    }

    /// The whole table up to half a degree above `maxApp`.
    func upTo(_ maxApp: Double, _ atm: Medium, cores: Int) -> Table {
        table(0, Int(ceil((jsMax(maxApp, seaAlt) + 0.5 - seaAlt) / step)) - 1, atm, cores)
    }

    /// The table from the sea horizon to level (0 degrees), or its first gap where the horizon is no lower.
    func toLevel(_ atm: Medium, cores: Int) -> Table { table(0, max(0, Int(ceil(-seaAlt / step)) - 1), atm, cores) }

    private func table(_ from: Int, _ to: Int, _ atm: Medium, _ cores: Int) -> Table {
        traceGaps((from...to).filter { g in locked { gaps[g] == nil } }, atm, cores)
        return locked {
            let parts = (from...to).map { gaps[$0]! }, end = nodes[to + 1]!
            return Table(a: parts.flatMap { $0.a } + [end.a], refr: parts.flatMap { $0.refr } + [end.refr], rough: parts.flatMap { $0.rough } + [false])
        }
    }

    /// Every node, and the refinement of every gap, is a ray of its own: shared out among `cores` cores, each with its own copy of
    /// the air (Medium.sibling), the same table as on one.
    private func traceGaps(_ wanted: [Int], _ atm: Medium, _ cores: Int) {
        if wanted.isEmpty { return }
        let ends = locked { Set(wanted.flatMap { [$0, $0 + 1] }).filter { nodes[$0] == nil }.sorted() }
        let ho = self.ho, R = self.R, floorM = self.floorM, near = self.near
        let traced: [Node] = ROYSPACalculator.onCores(ends.count, atm, cores) { m, k in
            let a = altitude(ends[k])
            return (a, m.refraction(ho, a, R, floorM, near))
        }
        let gapEnds: [(Node, Node)] = locked {
            for (k, i) in ends.enumerated() { nodes[i] = traced[k] }
            return wanted.map { (nodes[$0]!, nodes[$0 + 1]!) }
        }
        // The gaps near the sea horizon are halved until the refraction is linear across them (at most 5 times). Each round
        // halves all the gaps still open at once, so the rays of a round (most in a few gaps, the ones nearest the horizon)
        // are shared out among the cores too. The same table as halving them one gap at a time, depth first.
        struct Part { var g: Int; var p: Node; var q: Node; var depth: Int; var mid: Node? = nil; var rough = false; var done = false }
        func part(_ g: Int, _ p: Node, _ q: Node, _ depth: Int) -> Part { Part(g: g, p: p, q: q, depth: depth, done: !(p.a < seaAlt + 1)) }
        var parts = zip(wanted, gapEnds).map { g, ends in part(g, ends.0, ends.1, 0) }
        while true {
            let open = parts.filter { !$0.done }
            if open.isEmpty { break }
            let mids: [Node] = ROYSPACalculator.onCores(open.count, atm, cores) { m, i in
                let am = (open[i].p.a + open[i].q.a) / 2
                return (am, m.refraction(ho, am, R, floorM, near))
            }
            var next: [Part] = []
            next.reserveCapacity(parts.count + open.count)
            var k = 0
            for var g in parts {
                if g.done { next.append(g); continue }
                let m = mids[k]; k += 1
                let lin = (g.p.refr + g.q.refr) / 2
                if abs(m.refr - lin) <= 1e-4 {
                    g.done = true; next.append(g)
                } else if g.depth < 5 {
                    next.append(part(g.g, g.p, m, g.depth + 1))
                    next.append(part(g.g, m, g.q, g.depth + 1))
                } else {
                    g.mid = m; g.rough = true; g.done = true; next.append(g)
                }
            }
            parts = next
        }
        for g in wanted {
            var at: [Node] = [], rough: [Bool] = []
            for part in parts where part.g == g {
                at.append(part.p); rough.append(part.rough)
                if part.rough, let m = part.mid { at.append(m); rough.append(true) }
            }
            let made = Table(a: at.map { $0.a }, refr: at.map { $0.refr }, rough: rough)
            locked { gaps[g] = made }
        }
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
    /// Leave out a vantage spot that cannot beat the best one found (fromSet); false (tests): trace every one, for the same time.
    var skipSpots = true
    private var earlySunImages = false
    private var inversionRamp = true
    private var realHeights = true
    private var adjusting = false
    private let sun = SolarCoordinates()
    private var lastNoon: (jdDay: Double, lonWest: Double, dt: DeltaTSettings, declNoon: Double, eot: Double)? = nil
    private var resultCache: [(date: LocalDate, values: [ResultKey: Double])] = []

    /// Refraction at apparent altitudes a; rough[i]: between a[i] and a[i + 1] it isn't smooth enough to interpolate.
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
            let (e0, azimuth) = Self.trueAltAz(sun.coords(deltaTSettings, jd), latitude, longitude, elevationMeters)
            return [e0, e0 + refractionCorrection(e0), azimuth]
        }
    }

    /// The topocentric true altitude and azimuth (deg) of the Sun at the place `sc` (solarCoords).
    static func trueAltAz(_ sc: [Double], _ latitude: Double, _ longitude: Double, _ elevationMeters: Double) -> (Double, Double) {
        let alpha = sc[0], delta = sc[1], nu = sc[3], radius = sc[4]
        var h = (nu + longitude - alpha).truncatingRemainder(dividingBy: 360.0)
        h = (h + 360).truncatingRemainder(dividingBy: 360)
        let xi = 8.794 / (3600.0 * radius)
        let u = atan(0.99664719 * tanD(latitude))
        let x = cos(u) + (elevationMeters / 6378140.0) * cosD(latitude)
        let y = 0.99664719 * sin(u) + (elevationMeters / 6378140.0) * sinD(latitude)
        let deltaAlpha = toDeg(atan2(-x * sinD(xi) * sinD(h), cosD(delta) - x * sinD(xi) * cosD(h)))
        let deltaPrime = toDeg(atan2((sinD(delta) - y * sinD(xi)) * cosD(deltaAlpha), cosD(delta) - x * sinD(xi) * cosD(h)))
        let hPrime = h - deltaAlpha
        let e0 = asinD(sinD(latitude) * sinD(deltaPrime) + cosD(latitude) * cosD(deltaPrime) * cosD(hPrime))
        let gamma = toDeg(atan2(sinD(hPrime), cosD(hPrime) * sinD(latitude) - tanD(deltaPrime) * cosD(latitude)))
        var azimuth = (gamma + 180.0).truncatingRemainder(dividingBy: 360.0)
        azimuth = (azimuth + 360).truncatingRemainder(dividingBy: 360)
        return (e0, azimuth)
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
        let full = set.fullHorizons == true, sunrise = ev == .sunrise
        var first = Int.max   // this many are traced whatever they can reach
        if set.mode == "vantage" && pts.count > 1 && (!full || skipSpots) {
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
                let isNear = pts.map { p in
                    (p.wins?[ev.rawValue] ?? []).contains { win in
                        guard win.count >= 2 else { return false }
                        let lo = win[0], hi = win[1]
                        let w = ((hi - lo).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) + 6
                        let from = lo - 3
                        let inside: (Double) -> Bool = { a in ((a - from).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) <= w }
                        return inside(span.0) || inside(span.1) || ((from - span.0).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) <= span.1 - span.0
                    }
                }
                let near = pts.indices.filter { isNear[$0] }.map { pts[$0] }
                if !near.isEmpty {
                    if full { first = near.count; pts = near + pts.indices.filter { !isNear[$0] }.map { pts[$0] } } else { pts = near }
                }
            }
        }
        var out: [VisibleEvent] = []
        var minKm = 1.0
        if case .object(let o)? = set.params, case .number(let v)? = o["minKm"] { minKm = v }
        // the thresholds of both events in two days' air stay cached for the whole set
        thresholdCache.limit = max(thresholdCache.limit, 4 * set.points.count)
        let searches = pts.map { p in
            eventSearch(date, pointGeo(p), p.horizon(ev)!, ev, opts, ObserverHeight(heightM: p.height, groundM: p.ground, nearM: minKm * 1000))
        }
        // First the spots that win near today's direction, and how good each of the others could be at best (its sea horizon and
        // refraction table, which its own time needs too; no ridge is traced). Then the others, the most promising first, each only
        // if it could still beat the best found by then: the best time is the same as with every spot traced.
        let skip = !earlySunImages && first < pts.count
        let firstPass = overSpots(pts.count) { core, sun, i in searches[i].find(core, sun, onBound: skip && i >= first) }
        var times = firstPass.indices.map { i in skip && i >= first ? Double.nan : finished(searches[i], firstPass[i]) }
        if skip {
            let sign = sunrise ? 1.0 : -1.0   // smaller sign * time: better
            let best = LeastSoFar(times.filter { $0.isFinite }.map { sign * $0 }.min() ?? .infinity)
            // the most the inversion correction (finished) can bring a sunrise forward
            let earlier = sunrise && opts.inversionCorrection == true ? INVERSION_SECONDS * 1000 : 0
            // a spot whose bound isn't known is traced, and early (its time may be any)
            let bounds = firstPass.map { $0.isFinite ? sign * Self.epochMs($0) - earlier : -Double.infinity }
            let rest = (first..<pts.count).sorted { x, y in bounds[x] != bounds[y] ? bounds[x] < bounds[y] : x < y }
            let traced = overSpots(rest.count) { core, sun, j in
                if bounds[rest[j]] > best.value { return .nan }
                let jd = searches[rest[j]].find(core, sun, onBound: false)
                if jd.isFinite { best.take(sign * Self.epochMs(jd)) }
                return jd
            }
            for (j, i) in rest.enumerated() { times[i] = finished(searches[i], traced[j]) }
        }
        for (i, p) in pts.enumerated() where times[i].isFinite {
            out.append(VisibleEvent(epochMs: times[i], lat: p.lat, lon: p.lon, height: p.height))
        }
        // Array.prototype.sort is stable
        out = out.enumerated().sorted { x, y in
            let c = ev == .sunrise ? x.element.epochMs - y.element.epochMs : y.element.epochMs - x.element.epochMs
            return c != 0 ? c < 0 : x.offset < y.offset
        }.map { $0.element }
        return out
    }

    /// The least value found so far, shared by the cores.
    private final class LeastSoFar: @unchecked Sendable {
        private let lock = NSLock()
        private var least: Double
        init(_ v: Double) { least = v }
        var value: Double { lock.lock(); defer { lock.unlock() }; return least }
        func take(_ v: Double) { lock.lock(); least = min(least, v); lock.unlock() }
    }

    /// Hands out 0, 1, 2, ... to the cores.
    private final class NextItem: @unchecked Sendable {
        private let lock = NSLock()
        private var i = 0
        func take() -> Int { lock.lock(); defer { i += 1; lock.unlock() }; return i }
    }

    /// `work` (core, the Sun, spot) for 0..<n spots, the results in order. With at least a spot a core, each core takes whole spots,
    /// one after another, tracing in its own copy of the air: a spot's sea horizon and ridges are searches, each ray from the one
    /// before, so only its refraction table can be shared out among the cores (onCores), as is done with fewer spots (core nil).
    /// The answers are the same either way. The calling thread holds the calculator's lock and waits, so `work` must not use the
    /// calculator.
    private func overSpots(_ n: Int, _ work: (Int?, SolarCoordinates, Int) -> Double) -> [Double] {
        let k = min(parallelCores, ProcessInfo.processInfo.activeProcessorCount)
        if k <= 1 || n < k { return (0..<n).map { work(nil, sun, $0) } }
        let suns = (0..<k).map { _ in SolarCoordinates(copying: sun) }
        let results = CoreResults<Double>(n), next = NextItem()
        withoutActuallyEscaping(work) { work in
            DispatchQueue.concurrentPerform(iterations: k) { c in
                var i = next.take()
                while i < n {
                    results.put(i..<(i + 1), [work(c, suns[c], i)])
                    i = next.take()
                }
            }
        }
        return results.all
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
        let table = refrTableStore.ladder(atm.key, ho, R, seaAlt, floorM, nil).upTo(seaAlt + 5, atm, cores: parallelCores)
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
                func seaAltOver(_ f: Double) -> Double {
                    if let v = seaOver.m[f] { return v }
                    let v = atm.seaHorizon(ho, R, f, nearFor(f))
                    seaOver.m[f] = v
                    return v
                }
                var farM = (p.distanceKm ?? .nan) * 1000
                var a = elevationOver(fl, p.heightM ?? .nan, farM)
                for alt in p.alternates ?? [] where alt.count >= 2 { a = nanMax(a, elevationOver(fl, alt[1], alt[0] * 1000)); farM = nanMax(farM, alt[0] * 1000) }
                if floorHorizonCounts(atm, ho, p.heightM ?? .nan, farM, fl, R, terrainRays: terrainRays) { a = nanMax(a, seaAltOver(fl)) }
                return nanMax(a, seaAltOver(min(floorM, fl)))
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
    /// the eye). With the server's candidates for this very place and height (`own`), the base is found from that place and
    /// eye, at the entry nearest the Sun's azimuth (they lie every 0.5 deg, so at most 0.25 off), and fromKm is 0. Without
    /// them: the candidates of the set's point nearest the place with an entry within 1 deg of the Sun's azimuth.
    /// nil when no point has candidates there (the caller counts as before).
    public func getBaseLevelFromSet(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, azimuthDeg: Double, own: OwnBase? = nil) -> SetBaseLevel? {
        lock.lock(); defer { lock.unlock() }
        if let own = own {
            func gap(_ q: HorizonPoint) -> Double {
                let turn = ((q.azimuthDeg - azimuthDeg).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                return abs((turn + 540).truncatingRemainder(dividingBy: 360) - 180)
            }
            if let e = (own.point.horizon(ev) ?? []).filter({ $0.baseCandidates != nil }).min(by: { gap($0) < gap($1) }) {
                let eye = own.point.height
                let spot = GeoLocation(locationName: "base", latitude: g.getLatitude(), longitude: g.getLongitude(), elevation: max(0, eye), timeZone: g.getTimeZone())
                if let b = getBaseLevel(date, spot, e.baseCandidates!, ev, ObserverHeight(heightM: eye, groundM: own.point.ground)) {
                    return SetBaseLevel(baseM: b.baseM, aboveM: max(0, eye - b.baseM), eyeM: eye, horizonKm: b.horizonKm, apparentDeg: b.apparentDeg, fromKm: 0)
                }
            }
        }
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
        let core = HorizonThresholds.Core()
        func air() -> Medium {
            let m = kept ?? weakAtm ?? remake()
            return core.index.flatMap { m.sibling($0) } ?? m
        }
        let terrainRays = self.terrainRays, images = self.terrainImages, earlySunImages = self.earlySunImages
        let store = refrTableStore, allCores = parallelCores, airKey = atm.key
        func cores() -> Int { core.index == nil ? allCores : 1 }
        // a floor's NearFloor: the base surface within nearM, where the floor is higher
        func nearFor(_ fl: Double) -> NearFloor? { nearM > 0 && fl > base ? NearFloor(m: nearM, floorM: base) : nil }
        let near = nearFor(floorM)
        func floorOf(_ p: HorizonPoint) -> Double { (p.floorM?.isFinite ?? false) ? p.floorM! : floorM }
        // the water (or level ground) horizon over a floor, per floor height
        var seaAlts: [Double: Double] = [:]
        func seaAltOver(_ fl: Double) -> Double {
            if let v = seaAlts[fl] { return v }
            let v = air().seaHorizon(ho, R, fl, nearFor(fl))
            seaAlts[fl] = v
            return v
        }
        /// the one over the lowest floor, which every point is at or above
        func seaAlt() -> Double { seaAltOver(floorM) }
        // Behind a ridge its floor says nothing, but the sea (or the basin floor) is still there: no ray aimed below its horizon gets
        // past, so a point seen lower than that (a hilltop with the open sea beyond) is hidden by it
        let lowFloor = min(base, floorM)
        func lowSea() -> Double { seaAltOver(lowFloor) }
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
                var app: Double, sea = lowSea()
                if let el = p.elevationDeg {
                    app = el
                    sea = jsMax(sea, seaAlt())
                } else {
                    // this direction's own floor (the server's floorM), else the one for the whole horizon
                    let fl = floorOf(p)
                    let elevation: (Double, Double, Bool) -> Double = { hm, dm, main in
                        terrainRays
                            ? terrainElevation(air(), ho, hm, dm, R, fl, images, nearFor(fl), main ? hint : nil)
                            : geometricElevation(ho, hm, dm, R) + terrestrialRefraction(air(), ho, hm, hypot(dm, (R + hm) * cos(dm / R) - (R + ho)))
                    }
                    app = elevation(p.heightM ?? .nan, (p.distanceKm ?? .nan) * 1000, true)
                    var farM = (p.distanceKm ?? .nan) * 1000
                    for alt in p.alternates ?? [] where alt.count >= 2 { app = jsMax(app, elevation(alt[1], alt[0] * 1000, false)); farM = jsMax(farM, alt[0] * 1000) }
                    if floorHorizonCounts(air(), ho, p.heightM ?? .nan, farM, fl, R, terrainRays: terrainRays) { sea = jsMax(sea, seaAltOver(fl)) }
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

        var known: RefractionLadder? = nil
        func ladder() -> RefractionLadder {
            if let l = known { return l }
            let l = store.ladder(airKey, ho, R, seaAlt(), floorM, near)
            known = l
            return l
        }
        func refrAt(_ a: Double) -> Double {
            // a ridge below the level horizon over floorM: outside the table, and beyond the ridge only lowFloor holds
            if a < seaAlt() { return scale * air().refraction(ho, max(a, lowSea() + 1e-7), R, lowFloor) }
            let tb = ladder().around(a, air, cores: cores()), A = tb.a, tab = tb.refr, N = tab.count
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
        let lowerBound: () -> Double
        if earlySunImages {
            // the lowest true altitude a ray at or above each table node reaches: it needs the table as high as the highest
            // point, so every point is traced first, as before
            for k in 0..<n { _ = appAt(k) }
            let maxApp = apps.reduce(-Double.infinity, jsMax)
            let tb = ladder().upTo(maxApp, air(), cores: cores())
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
            let least = thr.reduce(Double.infinity) { $0.isNaN || $1.isNaN ? .nan : min($0, $1) }
            lowerBound = { least }
        } else {
            var thr = [Double](repeating: .nan, count: n)
            thrAt = { k in
                if thr[k].isNaN { let app = appAt(k); thr[k] = app - refrAt(app) }
                return thr[k]
            }
            // every point is at or above the sea horizon over lowFloor (lowSea), so its threshold is at or above that horizon's: the
            // true altitude climbs with the apparent one, but for the part of a degree it can fall by in an inversion (leastFrom),
            // well within the margin the search for the time starts with
            var lowest: Double? = nil
            lowerBound = {
                if let v = lowest { return v }
                let v = lowSea() - refrAt(lowSea())
                lowest = v
                return v
            }
        }
        // A ridge is never seen below its geometric elevation less a margin that follows from the air: a ray bending away from the
        // Earth with curvature c over a length L arrives at most c L / 2 under the straight line (terrestrialRefraction's formula
        // at the air's least curvature), and the tracer stops within RAY_TOLERANCE_M of the target. Apparent is then at least
        // max(that, sea horizon), and the threshold at least the lowest one from there up (leastFrom).
        var bent: Double? = nil
        func bend() -> Double {
            if let v = bent { return v }
            var top = ho, far = 1.0, steepest = 0.0
            func take(_ km: Double, _ m: Double) { top = max(top, m); far = max(far, km * 1000); steepest = max(steepest, abs(m - ho) / (km * 1000)) }
            for p in profile where p.elevationDeg == nil {
                take(p.distanceKm ?? .nan, p.heightM ?? .nan)
                for alt in p.alternates ?? [] where alt.count >= 2 { take(alt[0], alt[1]) }
            }
            let v = max(0, -air().minCurvature(min(base, floorM), top + far * far / (8 * R), min(1, steepest)))
            bent = v
            return v
        }
        func lowestSeen(_ distKm: Double, _ heightM: Double) -> Double {
            let d = distKm * 1000
            return geometricElevation(ho, heightM, d, R) - (bend() * d / 2 + RAY_TOLERANCE_M / d) / DEG
        }
        // The true altitude a ray leads to climbs with the apparent one from level up: the higher a ray starts, the steeper it crosses
        // each layer. A ray aimed below level turns back up at its lowest point, and just under a layer that bends light more than
        // the air beneath it (an inversion) its refraction can grow faster than it is raised: there the true altitude falls.
        /// The lowest true altitude any ray aimed at a[i] or higher leads to; rough[i]: as in the table.
        struct LeastTrue { var a: [Double], least: [Double], rough: [Bool] }
        /// the lowest true altitude of a table's altitudes from each up to level; between two where the table is rough, by more rays
        func leastToLevel(_ seaAlt: Double, _ floorM: Double, _ near: NearFloor?) -> LeastTrue {
            let tb = store.ladder(airKey, ho, R, seaAlt, floorM, near).toLevel(air(), cores: cores())
            func trueOf(_ a: Double, _ refr: Double) -> Double { refr.isFinite ? a - scale * refr : -.infinity }   // no such ray: not known
            func between(_ a: Double, _ ta: Double, _ b: Double, _ tb: Double, _ depth: Int) -> Double {
                let m = (a + b) / 2, tm = trueOf(m, air().refraction(ho, m, R, floorM, near))
                if !tm.isFinite || depth == 0 || abs(tm - (ta + tb) / 2) <= LEAST_SLACK_DEG { return tm }
                return min(between(a, ta, m, tm, depth - 1), between(m, tm, b, tb, depth - 1))
            }
            let t = zip(tb.a, tb.refr).map { trueOf($0, $1) }
            var least = t
            for k in stride(from: t.count - 2, through: 0, by: -1) {
                least[k] = min(t[k], least[k + 1])
                if tb.rough[k] && least[k].isFinite { least[k] = min(least[k], between(tb.a[k], t[k], tb.a[k + 1], t[k + 1], ROUGH_HALVINGS)) }
            }
            return LeastTrue(a: tb.a, least: least, rough: tb.rough)
        }
        var overFloor: LeastTrue? = nil, overLow: LeastTrue? = nil
        func levelOverFloor() -> LeastTrue {
            if let v = overFloor { return v }
            let v = leastToLevel(seaAlt(), floorM, near)
            overFloor = v
            return v
        }
        func levelOverLow() -> LeastTrue {
            if lowFloor == floorM { return levelOverFloor() }
            if let v = overLow { return v }
            let v = leastToLevel(lowSea(), lowFloor, nil)
            overLow = v
            return v
        }
        /// a true altitude no ray aimed at `a` or higher leads below (`a`: at or above lowSea)
        func leastFrom(_ a: Double) -> Double {
            let own = a - refrAt(a)
            if a >= 0 || kept != nil || own.isNaN { return own }
            let up = a < seaAlt() ? levelOverLow() : levelOverFloor()
            var i = 0   // the first of the table's altitudes above a, or the last at or below it where the table is rough between them
            while i < up.a.count - 1 && up.a[i] <= a && !(up.rough[i] && up.a[i + 1] > a) { i += 1 }
            return min(own, up.least[i] - LEAST_SLACK_DEG)
        }
        // kept: asked at every step of a time search, and refrAt can be a whole ray (a rough node)
        var bounds = [Double](repeating: .nan, count: n)
        func boundAt(_ k: Int) -> Double {
            if !bounds[k].isNaN { return bounds[k] }
            let p = profile[order[k]]
            var low: Double
            if let el = p.elevationDeg { low = el } else {
                low = lowestSeen(p.distanceKm ?? .nan, p.heightM ?? .nan)
                for alt in p.alternates ?? [] where alt.count >= 2 { low = jsMax(low, lowestSeen(alt[0], alt[1])) }
            }
            if low <= lowSea() { bounds[k] = leastFrom(lowSea()) } else {
                bounds[k] = leastFrom(low)
                // from a ray of its own (refrAt), while the point's threshold may be interpolated in the table
                if low < seaAlt() { bounds[k] = bounds[k].isFinite ? bounds[k] - THRESHOLD_SLACK_DEG : leastFrom(lowSea()) }
            }
            return bounds[k]
        }
        return HorizonThresholds(azimuthDeg: azimuthDeg, core: core, lowerBound: lowerBound, apparent: appAt, threshold: thrAt, bound: boundAt)
    }

    /// Math.max: NaN if either is NaN.
    @inline(__always) func nanPropagatingMax(_ a: Double, _ b: Double) -> Double { jsMax(a, b) }

    /// `work` for 0..<n, shared out in contiguous runs among up to `cores` cores, each run with its own copy of `atm`
    /// (Medium.sibling); on this thread with `atm` itself when the medium has no copies, or for one item. The results in order,
    /// the same either way.
    static func onCores<T>(_ n: Int, _ atm: Medium, _ cores: Int, _ work: (Medium, Int) -> T) -> [T] {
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
        let search = eventSearch(date, g, profile, ev, options, observer)
        return finished(search, search.find(nil, sun, onBound: false))
    }

    /// What a visible sunrise / sunset is searched for with (no ray is traced yet, but with setEarlySunImages).
    private func eventSearch(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ ev: SolarEvent,
                             _ options: VisibleOptions, _ observer: ObserverHeight) -> EventSearch {
        let limb = options.limb ?? "any"
        precondition(["any", "top", "bottom", "full"].contains(limb), "Unknown limb option '\(limb)'")
        let sDate = solarDate(date, g)
        let jd0 = julianDay0(sDate.year, sDate.month, sDate.day)
        let approx = jd0 + 0.5 - g.getLongitude() / 360
        let nh = getUTCNoon(localDate: sDate, geoLocation: g) / 24
        var jdNoon = jd0 + nh
        for k in [-1.0, 1.0] where abs(jd0 + nh + k - approx) < abs(jdNoon - approx) { jdNoon = jd0 + nh + k }
        return EventSearch(date: date, geo: g, event: ev, options: options, th: horizonThresholds(date, g, profile, ev, observer),
                           sd: getApparentSolarRadius(localDate: date), limb: limb, jdNoon: jdNoon, deltaT: deltaTSettings,
                           lat: g.getLatitude(), lon: g.getLongitude(), elevation: g.getElevation())
    }

    static func epochMs(_ jd: Double) -> Double { (jd - JD_UNIX_EPOCH) * 86400000 }

    /// The found moment (JD) as epoch ms, with the dawn inversion's correction if asked for.
    private func finished(_ s: EventSearch, _ jd: Double) -> Double {
        if !jd.isFinite { return .nan }
        var ms = Self.epochMs(jd)
        if s.options.inversionCorrection == true && s.event == .sunrise && !airIsPath(s.date, s.event, s.geo) {
            if inversionRamp { ms -= INVERSION_SECONDS * 1000 * inversionWeight(s.date, s.geo, s.th, jd) }
            else if inversionLikely(s.date, s.geo, s.th, jd) { ms -= INVERSION_SECONDS * 1000 }
        }
        return ms
    }

    /// The search for one visible sunrise / sunset over a profile. It uses nothing of the calculator's, so it can run on any thread.
    private struct EventSearch {
        let date: LocalDate, geo: GeoLocation, event: SolarEvent, options: VisibleOptions, th: HorizonThresholds
        let sd: Double, limb: String, jdNoon: Double, deltaT: DeltaTSettings
        let lat: Double, lon: Double, elevation: Double

        /// The moment (JD), NaN where the Sun isn't seen to rise / set. `core`, `sun`: see overSpots. `onBound`: the best it could
        /// be instead (no earlier sunrise, no later sunset is possible), without tracing a ridge.
        func find(_ core: Int?, _ sun: SolarCoordinates, onBound: Bool) -> Double {
            let single: Double? = limb == "top" ? Double.pi / 2 : limb == "bottom" ? -Double.pi / 2 : nil
            let nLimb = single != nil ? 1 : options.limbPoints ?? 24
            let all = limb == "full"
            let fine = (options.stepSeconds ?? 10) / 86400
            let az = th.azimuthDeg, n = az.count
            let maxGap = options.maxGapDeg ?? 10
            func sunTrue(_ jd: Double) -> (Double, Double) { ROYSPACalculator.trueAltAz(sun.coords(deltaT, jd), lat, lon, elevation) }
            func thrAt(_ k: Int) -> Double { onBound ? th.boundAt(k, on: core) : th.thrAt(k, on: core) }
            func thresholdAt(_ a0: Double) -> Double {
                let a = (a0.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                var lo: Int, hi: Int
                if a < az[0] || a >= az[n - 1] { lo = n - 1; hi = 0 }
                else {
                    lo = 0; hi = n - 1
                    while hi - lo > 1 { let m = (lo + hi) >> 1; if az[m] <= a { lo = m } else { hi = m } }
                }
                let gap = ((az[hi] - az[lo]).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                if gap == 0 { return jsMax(thrAt(lo), thrAt(hi)) }
                if gap > maxGap { return .nan }
                let off = ((a - az[lo]).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                let tLo = thrAt(lo), tHi = thrAt(hi)
                return tLo + (tHi - tLo) * off / gap
            }
            var outside = false
            func visible(_ jd: Double) -> Bool {
                let (alt, azi) = sunTrue(jd)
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
            let dir = event == .sunrise ? 1.0 : -1.0
            let minThr = th.lowerBound(on: core)
            let coarse = 5.0 / 1440, margin = 1.5
            var jd = jdNoon - dir * 0.5
            if visible(jd) { return .nan }
            func stillBelow(_ x: Double) -> Bool { dir * (jdNoon - x) > 0 && sunTrue(x + dir * coarse).0 < minThr - sd - margin }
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
            if outside && thresholdAt(sunTrue(jd).1).isNaN { return .nan }
            var a = prev, b = jd
            var i = 0
            while i < 30 && abs(b - a) * 86400 > SEARCH_TOLERANCE_S {
                let m = (a + b) / 2
                if visible(m) { b = m } else { a = m }
                i += 1
            }
            // the search stops up to its tolerance on the visible side of the moment: the bound is the other end
            return onBound ? b - dir * SEARCH_TOLERANCE_S / 86400 : b
        }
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
