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
    /// Of a profile cut to some directions: the whole one's lowest floor (nil: it has none) and lowest terrain (HorizonSetPoint.lowest).
    public var lowest: [Double?]?
    /// The observer is a horizon set's vantage point, whose visible sunrise and sunset have air of their own (AtmosphereProvider.visibleAir).
    public var ofSet: Bool
    public init(heightM: Double? = nil, groundM: Double? = nil, nearM: Double? = nil, lowest: [Double?]? = nil, ofSet: Bool = false) {
        self.heightM = heightM; self.groundM = groundM; self.nearM = nearM; self.lowest = lowest; self.ofSet = ofSet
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
    /// `held`: a forecast's air was found to hold the ray from one of the ridges looked at: it never leaves the air.
    final class Core { var index: Int? = nil; var held = false }
    private let core: Core
    private let lock = NSLock()
    private let lowest: () -> Double
    private let apparent: (Int) -> Double
    private let threshold: (Int) -> Double
    private let lowestSeen: (Int) -> Double
    private let clear: (Double, Double) -> (Double) -> Bool
    private let floor: (Double) -> Double
    private let known: (Int) -> Bool
    private let sure: (Double, Double, Double, Double) -> Double
    private let dip: () -> Double
    private let climb: () -> Double
    private var allApparent: [Double]?
    private var allThreshold: [Double]?

    /// The closures hold the lazy state they trace into; they are only ever called under this instance's lock.
    init(azimuthDeg: [Double], core: Core, lowerBound: @escaping () -> Double, apparent: @escaping (Int) -> Double,
         threshold: @escaping (Int) -> Double, lowestSeen: @escaping (Int) -> Double,
         clear: @escaping (Double, Double) -> (Double) -> Bool, floor: @escaping (Double) -> Double,
         known: @escaping (Int) -> Bool, sure: @escaping (Double, Double, Double, Double) -> Double, dip: @escaping () -> Double,
         climb: @escaping () -> Double) {
        self.azimuthDeg = azimuthDeg; self.core = core; self.lowest = lowerBound
        self.apparent = apparent; self.threshold = threshold
        self.lowestSeen = lowestSeen; self.clear = clear
        self.floor = floor; self.known = known; self.sure = sure; self.dip = dip; self.climb = climb
    }

    private func reading<T>(_ on: Int?, _ body: () -> T) -> T {
        lock.lock(); defer { core.index = nil; lock.unlock() }
        core.index = on
        return body()
    }

    /// See Core.
    var held: Bool { reading(nil) { core.held } }
    public var lowerBound: Double { lowerBound(on: nil) }
    public func appAt(_ k: Int) -> Double { appAt(k, on: nil) }
    func appAt(_ k: Int, on core: Int?) -> Double { reading(core) { apparent(k) } }
    public func thrAt(_ k: Int) -> Double { thrAt(k, on: nil) }
    func lowerBound(on core: Int?) -> Double { reading(core, lowest) }
    func thrAt(_ k: Int, on core: Int?) -> Double { reading(core) { threshold(k) } }
    /// An apparent elevation the k-th point is not below, from the ridge's geometry alone unless it is already traced.
    func lowestAt(_ k: Int, on core: Int?) -> Double { reading(core) { lowestSeen(k) } }
    /// See computeThresholds.
    func clearFrom(_ trueDeg: Double, _ fromDeg: Double, on core: Int?) -> (Double) -> Bool { reading(core) { clear(trueDeg, fromDeg) } }

    /// A true altitude no threshold of a point seen at an apparent altitude or higher is below by more than dipDeg, from one ray.
    func thrFloor(_ app: Double, on core: Int?) -> Double { reading(core) { floor(app) } }
    /// Whether the k-th point's ridge is already traced.
    func traced(_ k: Int) -> Bool { reading(nil) { known(k) } }
    /// See computeThresholds.
    func sureFrom(_ fromDeg: Double, _ top: Double, until: Double, most: Double, on core: Int?) -> Double { reading(core) { sure(fromDeg, top, until, most) } }
    /// How far (deg) a threshold can be below one of a lower apparent elevation (Medium.thresholdDip).
    func dipDeg(on core: Int?) -> Double { reading(core, dip) }
    /// The apparent altitude (deg, 0 or higher) from which up the true altitude a ray leads to only climbs with it (computeThresholds).
    func climbDeg(on core: Int?) -> Double { reading(core, climb) }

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

/// Where the ray tracer's search for a ridge stops: within this of the target, m (secantElevation).
private let RAY_TOLERANCE_M = 0.01
/// How far (m) from a ridge a ray that is taken to meet it can pass at most (secantElevation).
private let RAY_MISS_M = 1.0
/// How much lower (deg) a threshold interpolated in the refraction table is taken to be than one from a ray of its own, at most (the
/// website's THRESHOLD_SLACK_DEG): it decides only which points are traced.
private let THRESHOLD_SLACK_DEG = 0.01
/// How far (degrees) above the Sun's edge every ray is to lead for a ridge to surely hide it (clearFrom): the table is to 0.0001.
private let LEAST_SLACK_DEG = 0.001
/// How many rays sureFrom may take for a spot (a choice: its ridges cost some 40 such rays), and how far (deg) above one that shows
/// nothing it tries next.
private let SURE_RAYS = 16, SURE_STEP_DEG = 0.02
/// For how many ridges not yet traced sureFrom may take one ray (measured on the website: fewer slows small sets, more gains less in
/// an inversion).
private let RIDGES_PER_SURE_RAY = 2.0
/// The steps (deg of apparent elevation) at which cannotBeat takes single rays, each standing for the elevations up to the next (the
/// website's THRESHOLD_LEVEL_DEG): finer costs more rays, coarser rules out fewer spots.
private let THRESHOLD_LEVEL_DEG = 0.02
/// How much farther below level than the small-angle formula the sea horizon's bound is taken (computeThresholds): within 2 deg of
/// level its error is under 0.1%.
private let SEA_BOUND_MARGIN = 1.01
/// How far below the sea horizon's threshold the coarse search stops: the Sun moves less than 1.25 deg in its 5-minute steps.
private let COARSE_MARGIN_DEG = 1.5
/// How often a gap of the refraction table is halved at most.
private let GAP_HALVINGS = 5
/// How closely a visible sunrise / sunset is searched for, seconds.
private let SEARCH_TOLERANCE_S = 1e-3
/// Added to the longer night of a place's northernmost and southernmost points (longestNight), hours: far more than the points between
/// differ by from the longitude or the air, and 0.75 s of the 15 on the ramp at most.
private let NIGHT_SPARE_HOURS = 0.05
/// The steps (degrees of apparent elevation) of the refraction table's nodes.
private let LADDER_STEP_DEG = 0.1

/// The refraction tables, shared by the calculator's threshold views; its own lock, held only while one is looked up, so it can be
/// used from any thread whatever lock the caller holds.
final class RefractionTableStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = BoundedCache<String, RefractionLadder>(limit: 128)
    func ladder(_ airKey: String, _ ho: Double, _ R: Double, _ seaAlt: Double, _ floorM: Double, _ near: NearFloor?) -> RefractionLadder {
        let key = "\(airKey)|\(ho)|\(R)|\(seaAlt)|\(floorM)|\(near.map { "\($0.m)" } ?? "nil")|\(near.map { "\($0.floorM)" } ?? "nil")"
        lock.lock(); defer { lock.unlock() }
        return cache.get(key) { RefractionLadder(ho, R, seaAlt, floorM, near) }
    }
    func removeAll() { lock.lock(); cache.removeAll(); lock.unlock() }
}

/// Refraction versus apparent altitude from the sea horizon up: a node every 0.1 deg, the gaps between them refined near the
/// horizon. A single altitude (`at`) takes only the rays its own part of the table needs: a day's Sun crosses a narrow band of it, and
/// every gap's nodes are the same whichever others are traced. It holds no air (each caller passes its own), and its lock is not
/// held while tracing: two threads may trace the same gap, to the same values.
final class RefractionLadder: @unchecked Sendable {
    typealias Table = ROYSPACalculator.RefractionTable
    private typealias Node = (a: Double, refr: Double)
    private let ho: Double, R: Double, seaAlt: Double, floorM: Double, near: NearFloor?
    private let step = LADDER_STEP_DEG
    private let lock = NSLock()
    private var nodes: [Int: Node] = [:]
    /// gap g: from node g to node g + 1, its first node and those between them, and which of its parts are rough
    private var gaps: [Int: Table] = [:]
    /// the rays traced one by one, by altitude
    private var rays: [Double: Double] = [:]
    /// and those that only bound what can be seen (Medium.boundRefraction)
    private var bounds: [Double: Double] = [:]

    init(_ ho: Double, _ R: Double, _ seaAlt: Double, _ floorM: Double, _ near: NearFloor?) {
        self.ho = ho; self.R = R; self.seaAlt = seaAlt; self.floorM = floorM; self.near = near
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func altitude(_ i: Int) -> Double { i == 0 && (ho > floorM || near != nil) ? seaAlt + 1e-7 : seaAlt + Double(i) * step }

    /// the highest node at or below `a` (below the lowest: -infinity)
    func nodeUnder(_ a: Double) -> Double {
        var g = Int(floor((a - seaAlt) / step))
        while altitude(g + 1) <= a { g += 1 }
        while g >= 0 && altitude(g) > a { g -= 1 }
        return g < 0 ? -.infinity : altitude(g)
    }

    func ray(_ a: Double, _ atm: Medium) -> Double {
        if let v = locked({ rays[a] }) { return v }
        let v = atm.refraction(ho, a, R, floorM, near)
        locked { rays[a] = v }
        return v
    }

    func bound(_ a: Double, _ atm: Medium) -> Double {
        if let v = locked({ bounds[a] }) { return v }
        let v = atm.boundRefraction(ho, a, R, floorM)
        locked { bounds[a] = v }
        return v
    }

    /// The part of gap `g` (between two neighbouring nodes) reached by going, at each middle, to its lower half where `lower` says
    /// so: halved as traceGaps does.
    private func part(_ g: Int, _ atm: Medium, _ lower: (Double) -> Bool) -> (p: Double, q: Double, rough: Bool) {
        var p = altitude(g), q = altitude(g + 1), depth = 0
        while p < seaAlt + 1 {
            let m = (p + q) / 2
            if abs(ray(m, atm) - (ray(p, atm) + ray(q, atm)) / 2) <= 1e-4 { break }
            let low = lower(m)
            if depth == GAP_HALVINGS { return low ? (p, m, true) : (m, q, true) }
            if low { q = m } else { p = m }
            depth += 1
        }
        return (p, q, false)
    }

    /// Refraction at `a` by cubic Hermite interpolation on the table's (uneven) nodes, or by its own ray where the table is rough.
    func at(_ a: Double, _ atm: Medium) -> Double {
        var g = max(0, Int(floor((a - seaAlt) / step)))
        while altitude(g + 1) <= a { g += 1 }
        while g > 0 && altitude(g) > a { g -= 1 }
        let own = part(g, atm) { a < $0 }
        if own.rough { return ray(a, atm) }
        let p = own.p, q = own.q, fp = ray(p, atm), fq = ray(q, atm)
        /// the slope at x1, from its neighbours
        func slope(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let h0 = x1 - x0, h1 = x2 - x1
            let f0 = ray(x0, atm), f1 = ray(x1, atm), f2 = ray(x2, atm)
            return ((f1 - f0) / h0 * h1 + (f2 - f1) / h1 * h0) / (h0 + h1)
        }
        let sp: Double
        if p > altitude(g) { sp = slope(part(g, atm) { p <= $0 }.p, p, q) }
        else if g > 0 { sp = slope(part(g - 1, atm) { _ in false }.p, p, q) }
        else { sp = (fq - fp) / (q - p) }
        let sq = slope(p, q, q < altitude(g + 1) ? part(g, atm) { q < $0 }.q : part(g + 1, atm) { _ in true }.q)
        let h = q - p, t = (a - p) / h, t2 = t * t, t3 = t2 * t
        let low = (2 * t3 - 3 * t2 + 1) * fp + (t3 - 2 * t2 + t) * h * sp
        return low + (-2 * t3 + 3 * t2) * fq + (t3 - t2) * h * sq
    }

    /// An apparent altitude from which up no ray leads below true altitude `t`, as low as can be shown, but not looked for below
    /// `from`; seaAlt where that holds for every ray.
    ///
    /// The true altitude a ray leads to climbs with the apparent one from `climb` (level, unless a duct lies above the eye) up: the
    /// higher a ray starts, the steeper it crosses each layer. A ray aimed below level turns back up at its lowest point, and just under a layer that bends light more than the
    /// air beneath it (an inversion) its refraction can grow faster than it is raised: there the true altitude falls, by up to
    /// `dip` (Medium.thresholdDip) and within a few thousandths of a degree, which rays here and there can miss. So a ray below `climb`
    /// is to lead that much above t: then no higher one leads below it.
    func clearFrom(_ t: Double, _ from: Double, _ climb: Double, _ dip: Double, _ scale: Double, _ atm: Medium) -> Double {
        func over(_ a: Double) -> Double { let v = ray(a, atm); return v.isFinite ? a - scale * v - t : -.infinity }   // no such ray: not known
        let level = max(0, Int(ceil((climb - seaAlt) / step)))
        var low = altitude(level)
        if over(low) < 0 {
            var below = low, up = 0.5
            while over(low) < 0 { below = low; low += up; up *= 2; if low > 90 { return .infinity } }
            while low - below > THRESHOLD_SLACK_DEG { let m = (low + below) / 2; if over(m) < 0 { below = m } else { low = m } }
            return low
        }
        func clear(_ a: Double) -> Bool { over(a) >= (a < climb ? dip : 0) }
        var below = max(from, seaAlt)
        if below >= low || clear(below) { return min(below, low) }
        while low - below > LEAST_SLACK_DEG { let m = (low + below) / 2; if clear(m) { low = m } else { below = m } }
        return low
    }

    /// The whole table up to half a degree above `maxApp`.
    func upTo(_ maxApp: Double, _ atm: Medium, cores: Int) -> Table {
        table(0, Int(ceil((jsMax(maxApp, seaAlt) + 0.5 - seaAlt) / step)) - 1, atm, cores)
    }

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
        // The gaps near the sea horizon are halved until the refraction is linear across them (at most GAP_HALVINGS times). Each round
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
                } else if g.depth < GAP_HALVINGS {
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

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    /// The most steps of a ray (tests set fewer).
    var mostRaySteps = RAY_MOST_STEPS

    /// `body` under the lock, and whether one of its rays ran out of steps. Its answer then says nothing: the rest of its rays were not
    /// traced, and nothing traced is kept.
    private func traced<T>(_ body: () -> T) -> (value: T, ranOut: Bool) {
        locked {
            let work = RayWork(mostSteps: mostRaySteps)
            let value = RayWork.$current.withValue(work) { body() }
            if work.ranOut { thresholdCache.removeAll(); refrTableStore.removeAll() }
            return (value, work.ranOut)
        }
    }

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
    func atmosphereFor(_ d: LocalDate?, _ ev: SolarEvent?, _ g: GeoLocation?, _ heightM: Double, ofSet: Bool = false) -> Medium? {
        checkedAir(d, ev, g, ofSet: ofSet).map { atmosphereFromSpec(heightM, $0, surfaceLayer: seaSurfaceLayer, humidity: humidity, latitudeDeg: g?.getLatitude() ?? .nan) }
    }

    /// The provider's air for the event, if it passes the checks; nil: the default model. `ofSet`: for a horizon set's visible sunrise
    /// or sunset, whose own air is used where the provider has it.
    private func checkedAir(_ d: LocalDate?, _ ev: SolarEvent?, _ g: GeoLocation?, ofSet: Bool) -> AtmosphereSpec? {
        guard let provider = atmosphereProvider, let d = d, let ev = ev else { return nil }
        let place = g.map(ProviderPlace.init)
        let pd = PlainDate(d)
        if ofSet, let own = provider.visibleAir(on: pd, event: ev), AtmosphereGuard.specProblem(own) == nil,
           AtmosphereGuard.anomalyProblem(own, month: pd.month, place: place) == nil { return own }
        let spec = provider.atmosphere(on: pd, event: ev, at: place)
        let problem = AtmosphereGuard.specProblem(spec) ?? spec.flatMap { AtmosphereGuard.anomalyProblem($0, month: pd.month, place: place) }
        if let problem = problem { AtmosphereGuard.report("\(pd) \(ev.rawValue): \(problem)"); return nil }
        return spec
    }

    private func rayTracedHorizon(_ atm: Medium, _ heightM: Double, _ floorM: Double = 0) -> (dip: Double, refr: Double) {
        let R = getEarthRadius() * 1000
        return horizonCache.get("\(atm.key)|\(heightM)|\(floorM)|\(R)") {
            let (found, ranOut): ((dip: Double, refr: Double), Bool) = traced {
                let dip = -atm.seaHorizon(heightM, R, floorM)
                return (dip, atm.refraction(heightM, -dip + (heightM > floorM ? 1e-7 : 0), R, floorM))
            }
            if !ranOut { return found }
            AtmosphereGuard.report("horizon from \(heightM) m: \(RayWorkError())")
            return (.nan, .nan)                                    // the standard horizon instead, as for other air that gives none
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

    /// The horizon a visible time is looked for over.
    private enum Horizon {
        case set(HorizonSet), profile([HorizonPoint])
    }

    /// Visible sunrise (epoch ms, NaN if not seen) over a horizon set: the earliest among a vantage set's points. In a forecast's air by
    /// the three-second rule, or in the place's average air where that gives none (VisibleOptions.averageIfHeld).
    /// Throws RayWorkError when it couldn't be worked out, which is not "not seen": such a time is not to be kept.
    public func visibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ options: VisibleOptions = VisibleOptions()) throws -> Double {
        try sunrise(date, g, .set(set), options)
    }

    /// Visible sunrise over a plain profile for this observer (see the other).
    public func visibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ options: VisibleOptions = VisibleOptions()) throws -> Double {
        try sunrise(date, g, .profile(profile), options)
    }

    /// visibleSunrise, NaN also when it couldn't be worked out.
    public func getVisibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ options: VisibleOptions = VisibleOptions()) -> Double {
        (try? visibleSunrise(date, g, set, options)) ?? .nan
    }

    /// visibleSunrise over a plain profile, NaN also when it couldn't be worked out.
    public func getVisibleSunrise(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ options: VisibleOptions = VisibleOptions()) -> Double {
        (try? visibleSunrise(date, g, profile, options)) ?? .nan
    }

    private func sunrise(_ date: LocalDate, _ g: GeoLocation, _ horizon: Horizon, _ options: VisibleOptions) throws -> Double {
        try locked {
            let averages = options.averageIfHeld != false
            let ofSet: Bool
            if case .set = horizon { ofSet = true } else { ofSet = false }
            if averages, let air = checkedAir(date, .sunrise, g, ofSet: ofSet), Self.isForecastPath(air) {
                let high: Bool
                switch horizon {
                case .set(let set): high = set.points.contains { $0.height - $0.ground > SUNRISE_GROUND_LIMIT }
                case .profile: high = (options.eyeAboveGroundM ?? 0) > SUNRISE_GROUND_LIMIT
                }
                return try SunriseRule.time(air, high: high) { try readSunrise(date, g, horizon, options, $0) }
            }
            let one = try readSunrise(date, g, horizon, options, .forecast)
            return one.held && averages ? try readSunrise(date, g, horizon, options, .average).ms : one.ms
        }
    }

    /// The earliest time in the whole place, in the air asked for.
    private func readSunrise(_ date: LocalDate, _ g: GeoLocation, _ horizon: Horizon, _ options: VisibleOptions, _ request: SunriseRule.Request) throws -> SunriseRule.Reading {
        let provider = atmosphereProvider
        switch request {
        case .forecast: break
        case .version(let spec): atmosphereProvider = ClosureAtmosphereProvider { _, _, _ in spec }
        case .average: atmosphereProvider = provider?.monthly
        }
        defer { atmosphereProvider = provider }
        // (each reading lets go of its air: a dozen of them held together would be tens of megabytes)
        let (reading, ranOut) = traced {
            calculation {
                switch horizon {
                case .set(let set): return fromSet(date, g, set, .sunrise, options).reading
                case .profile(let profile): return visibleEvent(date, g, profile, .sunrise, options, ObserverHeight(heightM: options.observerHeightM))
                }
            }
        }
        if ranOut { throw RayWorkError() }
        return reading
    }

    /// Visible sunset over a horizon set: the latest among a vantage set's points.
    public func getVisibleSunset(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ options: VisibleOptions = VisibleOptions()) -> Double {
        getVisibleEvents(date, g, set, .sunset, options).first?.epochMs ?? .nan
    }

    /// Visible sunset over a plain profile.
    public func getVisibleSunset(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ options: VisibleOptions = VisibleOptions()) -> Double {
        let (reading, ranOut) = traced { calculation { visibleEvent(date, g, profile, .sunset, options, ObserverHeight(heightM: options.observerHeightM)) } }
        return ranOut ? .nan : reading.ms
    }

    /// The visible event from every relevant point of a set, best first, in the day's air as it is; none when it couldn't be worked out.
    public func getVisibleEvents(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, _ options: VisibleOptions = VisibleOptions()) -> [VisibleEvent] {
        let (found, ranOut) = traced { calculation { fromSet(date, g, set, ev, options) } }
        return ranOut ? [] : found.events
    }

    /// The vantage point of a set the date's visible sunrise (sunset) is seen from, or nil when it isn't seen.
    func getVisiblePoint(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, _ options: VisibleOptions = VisibleOptions()) -> HorizonSetPoint? {
        guard let best = getVisibleEvents(date, g, set, ev, options).first else { return nil }
        return set.points.first { $0.lat == best.lat && $0.lon == best.lon && $0.height == best.height }
    }

    private func fromSet(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, _ options: VisibleOptions) -> (events: [VisibleEvent], reading: SunriseRule.Reading) {
        precondition(!set.points.isEmpty, "Not a horizon profile or HorizonSet")
        let spots = set.eventSpots(ev)
        // a part of the horizon has only its days' directions
        if spots.isEmpty || !set.covers(PlainDate(date)) { return ([], SunriseRule.Reading(held: false)) }
        func pointGeo(_ p: HorizonSetPoint) -> GeoLocation {
            GeoLocation(locationName: g.getLocationName(), latitude: p.lat, longitude: p.lon, elevation: max(0, p.height), timeZone: g.getTimeZone())
        }
        var opts = options
        opts.maxGapDeg = options.maxGapDeg ?? 0.5
        var pts = spots
        let full = set.fullHorizons == true, sunrise = ev == .sunrise
        /// the sunrise / sunset over a level horizon in standard air
        func usual() -> Double {
            let provider = atmosphereProvider
            atmosphereProvider = nil
            defer { atmosphereProvider = provider }
            let d = solarDate(date, g)
            return utcToEpochMs(d, g, sunrise ? getUTCSunrise(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true)
                                : getUTCSunset(localDate: d, geoLocation: g, zenith: 90, adjustForElevation: true), ev)
        }
        if set.mode == "vantage" && pts.count > 1 && !full {
            let t = usual()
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
                if !near.isEmpty { pts = near }
            }
        }
        var out: [VisibleEvent] = []
        var minKm = 1.0
        if case .object(let o)? = set.params, case .number(let v)? = o["minKm"] { minKm = v }
        // the thresholds of both events in two days' air stay cached for the whole set
        thresholdCache.limit = max(thresholdCache.limit, 4 * set.points.count)
        var searches = pts.map { p in
            eventSearch(date, pointGeo(p), p.horizon(ev)!, ev, opts, ObserverHeight(heightM: p.height, groundM: p.ground, nearM: minKm * 1000,
                                                                                               lowest: p.lowest?[ev.rawValue], ofSet: true))
        }
        /// the found moments (JD), and the times (epoch ms)
        var jds = [Double](repeating: .nan, count: pts.count)
        var times: [Double]
        if set.mode == "vantage" && full && skipSpots && !earlySunImages && pts.count > 1 {
            // The most promising spots first (horizonAboveSun), each searched only up to the best time found by then: the best time is the
            // same as with every spot traced. The first is done before the others are shared out, so that each has one to beat.
            let sign = sunrise ? 1.0 : -1.0   // smaller sign * time: better
            if searches.contains(where: { $0.corrects }) {
                // the inversion rule's most: its whole correction by the night-length part of its weight alone
                let night = longestNight(date, pts.map(pointGeo))
                let share = inversionRamp ? linearRamp(night, 12.5, 13.5) : night > 13 ? 1 : 0
                for i in searches.indices where searches[i].corrects { searches[i].lead = night.isNaN ? INVERSION_SECONDS : INVERSION_SECONDS * share }
            }
            /// spots by how far their horizon stands above the Sun at a moment
            func ranked(_ spots: [Int], _ ms: Double) -> [Int] {
                let above = overSpots(spots.count) { core, sun, i in searches[spots[i]].horizonAboveSun(core, sun, ms / 86400000 + JD_UNIX_EPOCH) }.map { $0.isNaN ? -.infinity : $0 }
                return spots.indices.sorted { x, y in above[x] != above[y] ? above[x] < above[y] : x < y }.map { spots[$0] }
            }
            var order = Array(pts.indices)
            let t = usual()
            if t.isFinite { order = ranked(order, t) }
            times = [Double](repeating: .nan, count: pts.count)
            jds[order[0]] = searches[order[0]].find(nil, sun)
            times[order[0]] = finished(searches[order[0]], jds[order[0]])
            if times[order[0]].isFinite { order = [order[0]] + ranked(Array(order.dropFirst()), times[order[0]]) }
            let inOrder = order, searches = searches
            let best = LeastSoFar(times[order[0]].isFinite ? sign * times[order[0]] : .infinity)
            let rest = overSpots(pts.count - 1) { core, sun, j in
                let jd = searches[inOrder[j + 1]].find(core, sun, best: best.value)
                if jd.isFinite { best.take(sign * Self.epochMs(jd)) }   // before the correction, which only makes it better
                return jd
            }
            for (j, jd) in rest.enumerated() { jds[order[j + 1]] = jd; times[order[j + 1]] = finished(searches[order[j + 1]], jd) }
        } else {
            let all = searches
            jds = overSpots(pts.count) { core, sun, i in all[i].find(core, sun) }
            times = jds.enumerated().map { finished(all[$0.offset], $0.element) }
        }
        for (i, p) in pts.enumerated() where times[i].isFinite {
            out.append(VisibleEvent(epochMs: times[i], lat: p.lat, lon: p.lon, height: p.height))
        }
        // Array.prototype.sort is stable
        out = out.enumerated().sorted { x, y in
            let c = ev == .sunrise ? x.element.epochMs - y.element.epochMs : y.element.epochMs - x.element.epochMs
            return c != 0 ? c < 0 : x.offset < y.offset
        }.map { $0.element }
        guard let first = times.indices.filter({ times[$0].isFinite }).min(by: { sunrise ? times[$0] < times[$1] : times[$0] > times[$1] }) else {
            return (out, SunriseRule.Reading(held: jds.contains(Self.heldRay)))
        }
        return (out, reading(searches[first], jds[first], times[first], eye: pts[first].height - pts[first].ground))
    }

    /// A found time with what the three-second rule needs to know of the spot it is seen from.
    private func reading(_ s: EventSearch, _ jd: Double, _ ms: Double, eye: Double) -> SunriseRule.Reading {
        SunriseRule.Reading(ms: ms, held: false, eye: eye, angle: s.event == .sunrise && eye > SUNRISE_GROUND_LIMIT ? horizonAtSun(s.geo, s.th, jd) : 0)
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
        let results = CoreResults<Double>(n), next = NextItem(), rays = RayWork.current
        withoutActuallyEscaping(work) { work in
            DispatchQueue.concurrentPerform(iterations: k) { c in
                RayWork.$current.withValue(rays) {
                    var i = next.take()
                    while i < n {
                        results.put(i..<(i + 1), [work(c, suns[c], i)])
                        i = next.take()
                    }
                }
            }
        }
        return results.all
    }

    /// The profile reduced to the true altitude the Sun must reach at each azimuth.
    public func getHorizonThresholds(_ date: LocalDate, _ g: GeoLocation, _ profile: [HorizonPoint], _ ev: SolarEvent,
                                     _ observer: ObserverHeight = ObserverHeight()) -> HorizonThresholds {
        traced {
            let th = horizonThresholds(date, g, profile, ev, observer)
            // every point traced here, so that drawing with them (HorizonScene, on the main thread) never traces
            _ = th.apparentDeg; _ = th.thresholdDeg
            return th
        }.value
    }

    /// The refraction in the air the visible sunrise / sunset of a date is computed with, for an observer.
    public func getRefractionFor(_ date: LocalDate, _ g: GeoLocation, _ ev: SolarEvent, _ observer: ObserverHeight = ObserverHeight()) -> RefractionView {
        lock.lock(); defer { lock.unlock() }
        let ho = (observer.heightM?.isFinite ?? false) ? observer.heightM! : max(0, g.getElevation())
        let floorM = ho < 0 ? min((observer.groundM?.isFinite ?? false) ? observer.groundM! : ho, ho) : 0
        let R = getEarthRadius() * 1000
        let provided = atmosphereFor(date, ev, g, ho, ofSet: observer.ofSet)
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
    /// them: the candidates of the set's point nearest the place with an entry within 1 deg of the Sun's azimuth, or of `standIn`, those
    /// for another height or a place nearby, where it is nearer.
    /// nil when no point has candidates there (the caller counts as before).
    public func getBaseLevelFromSet(_ date: LocalDate, _ g: GeoLocation, _ set: HorizonSet, _ ev: SolarEvent, azimuthDeg: Double, own: OwnBase? = nil,
                                    standIn: OwnBase? = nil) -> SetBaseLevel? {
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
        for p in ((own ?? standIn).map { [$0.point] } ?? []) + set.points {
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
            if let l = observer.lowest, l.count > 1, let land = l[1] { floorM = min(floorM, land) }
        }
        let floors = profile.compactMap { $0.floorM }.filter { $0.isFinite }
        let base = floorM
        // (of a cut profile: the whole one's floors too, unless it has directions without one)
        let wholeFloor = observer.lowest?.first
        if floors.count == profile.count, wholeFloor == nil || wholeFloor! != nil {
            floorM = min(ho < 0 ? floorM : .infinity, (wholeFloor ?? nil) ?? .infinity, floors.min() ?? .infinity)
        }
        let nearM = floors.isEmpty ? 0 : ((observer.nearM?.isFinite ?? false) ? observer.nearM! : 1000)
        let R = getEarthRadius() * 1000
        let spec = checkedAir(date, ev, g, ofSet: observer.ofSet)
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
        // Each sea horizon is a search of several rays, so they wait until a point or a time is traced: a spot ruled out before that
        // (cannotBeat) needs none, only an altitude they are not below (seaBound).
        /// a surface as far below lowFloor as the eye is above it (or the lowest land): what a ray at seaBound may come down to
        let deepFloor = max(LOWEST_LAND_M, lowFloor - (ho - lowFloor))
        // A ray that bends towards the Earth by at least c is at every distance no higher than one that bends by c all along, which
        // aimed at an angle a below level comes down a^2 / (2 (1/R - c)) (small angles; SEA_BOUND_MARGIN covers their error). Aimed
        // lower than this it meets the surface, whatever the air: the sea horizon over lowFloor is not below it. NaN: not known.
        var bound: Double? = nil
        func seaBound() -> Double {
            if let v = bound { return v }
            var v = Double.nan
            let fall = 2 * (ho - lowFloor)
            if fall > 0 && deepFloor < lowFloor {
                let steepest = 2 * (fall / R).squareRoot()   // twice the straight line's: checked below
                let a = SEA_BOUND_MARGIN * (fall * max(0, 1 / R - air().minCurvature(deepFloor, ho, steepest))).squareRoot()
                if a <= steepest { v = -a / DEG }
            }
            bound = v
            return v
        }
        /// an altitude the sea horizon over lowFloor is not below; itself once it is known
        func leastSea() -> Double { seaAlts[lowFloor] != nil || seaBound().isNaN ? lowSea() : seaBound() }
        // The rays that tell which ridges stand clear of the sea horizon (aboveSea, clearFrom): a table's nodes from the step at or below
        // seaBound, so the sea horizon need not be known. nil: that horizon is a formula in this air (no path), or not bounded, or every ray counts.
        let isPath = atm.supportsHeightAt
        var open: RefractionLadder?? = nil
        func openLadder() -> RefractionLadder? {
            if let l = open { return l }
            let l = !isPath || earlySunImages || seaBound().isNaN ? nil
                : store.ladder(airKey, ho, R, floor(seaBound() / LADDER_STEP_DEG) * LADDER_STEP_DEG, floorM, near)
            open = .some(l)
            return l
        }
        /// the lowest altitude a ray is known to clear the surface at, and the highest one is known to meet it at
        var clearAt = Double.infinity, meetsAt = -Double.infinity
        /// Whether a point seen at `a` surely stands above the sea horizon over floorM (so over lowFloor too): the ray of the table's
        /// node under it clears the surface. The same for a point whichever was asked about first.
        func aboveSea(_ a: Double) -> Bool {
            guard a.isFinite, let l = openLadder() else { return false }
            let under = l.nodeUnder(a)
            if under >= clearAt { return true }
            if under <= meetsAt || !(under > seaBound()) { return false }
            let clears = l.ray(under, air()).isFinite
            if clears { clearAt = under } else { meetsAt = under }
            return clears
        }
        let n = profile.count
        precondition(n >= 2, "Horizon profile needs at least two points")
        /// a point's azimuth in [0, 360)
        func azOf(_ i: Int) -> Double { (profile[i].azimuthDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
        // the points by azimuth (equal azimuths keep the profile's order)
        let order = (0..<n).sorted { x, y in let ax = azOf(x), ay = azOf(y); return ax != ay ? ax < ay : x < y }
        // each point's apparent elevation (the sea horizon over its floor where that is higher), NaN until traced
        var apps = [Double](repeating: .nan, count: n)
        func trace(_ i: Int) {
            let p = profile[i]
            var app: Double
            /// the horizon over the point's floor, where that counts
            var over: Double? = nil
            if let el = p.elevationDeg {
                app = el
                if !aboveSea(el) { over = seaAlt() }
            } else {
                // this direction's own floor (the server's floorM), else the one for the whole horizon
                let fl = floorOf(p)
                let elevation: (Double, Double) -> Double = { hm, dm in
                    terrainRays
                        ? terrainElevation(air(), ho, hm, dm, R, fl, images, nearFor(fl))
                        : geometricElevation(ho, hm, dm, R) + terrestrialRefraction(air(), ho, hm, hypot(dm, (R + hm) * cos(dm / R) - (R + ho)))
                }
                app = elevation(p.heightM ?? .nan, (p.distanceKm ?? .nan) * 1000)
                var farM = (p.distanceKm ?? .nan) * 1000
                for alt in p.alternates ?? [] where alt.count >= 2 { app = jsMax(app, elevation(alt[1], alt[0] * 1000)); farM = jsMax(farM, alt[0] * 1000) }
                if floorHorizonCounts(air(), ho, p.heightM ?? .nan, farM, fl, R, terrainRays: terrainRays) { over = seaAltOver(fl) }
            }
            apps[i] = over == nil && aboveSea(app) ? app : jsMax(app, jsMax(lowSea(), over ?? -.infinity))
        }
        /// the k-th point by azimuth's apparent elevation
        func appAt(_ k: Int) -> Double {
            let i = order[k]
            if apps[i].isNaN { trace(i) }
            return apps[i]
        }

        var known: RefractionLadder? = nil
        func ladder() -> RefractionLadder {
            if let l = known { return l }
            let l = store.ladder(airKey, ho, R, seaAlt(), floorM, near)
            known = l
            return l
        }
        /// From the table; a direct trace where one of its nodes is a blocked ray. In a forecast's air (a path) always by a ray of its
        /// own: the table is checked at its midpoints only, and where such air changes sharply it was up to 0.9 s of sunrise off
        /// between them, while a day's Sun crosses too few ridges for it to save any time.
        func refrAt(_ a: Double) -> Double {
            let open = aboveSea(a)
            // a ridge below the level horizon over floorM: outside the table, and beyond the ridge only lowFloor holds
            if !open && a < seaAlt() { return scale * air().refraction(ho, max(a, lowSea() + 1e-7), R, lowFloor) }
            if isPath {
                // (the grazing ray itself is nudged up as the table's first node is)
                let own = open || !(ho > floorM || near != nil) ? a : max(a, seaAlt() + 1e-7)
                return scale * air().refraction(ho, own, R, floorM, near)
            }
            let m = air(), v = ladder().at(a, m)
            return scale * (v.isFinite ? v : m.refraction(ho, a, R, floorM, near))
        }
        /// (-infinity: the lowest threshold, the sea horizon's over lowFloor)
        func thrFloor(_ app: Double) -> Double {
            // no point is seen below seaBound; a ray leads to the same altitude whatever surface it clears, so one that would meet
            // this one is let down to deepFloor, and the sea horizon need not be known
            let least = seaBound()
            if !least.isNaN {
                let a = max(app, least), v = store.ladder(airKey, ho, R, least, deepFloor, nil).bound(a, air())
                if v.isFinite { return a - scale * v - THRESHOLD_SLACK_DEG }
            }
            let low = lowSea(), sea = seaAlt(), a = app == -.infinity ? low : app
            let v = a < sea ? air().refraction(ho, a == low ? a + 1e-7 : a, R, lowFloor)
                : ladder().ray(a == sea && (ho > floorM || near != nil) ? a + 1e-7 : a, air())
            return v.isFinite ? a - scale * v - THRESHOLD_SLACK_DEG : -.infinity
        }
        /// the true altitude the ray at an apparent one leads to; NaN: to none
        func trueAt(_ app: Double) -> Double {
            let t = app - refrAt(app)
            if isPath && t.isNaN { core.held = true }
            return t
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
                let app = appAt(k), t = trueAt(app)
                var j = 0
                while j < N && A[j] <= app { j += 1 }
                return min(t, lowestAbove[j])
            }
            thrAt = { thr[$0] }
            let least = thr.reduce(Double.infinity) { $0.isNaN || $1.isNaN ? .nan : min($0, $1) }
            lowerBound = { least }
        } else {
            // (NaN is an answer too: a ray that leads nowhere. It is not traced again)
            var thr = [Double](repeating: .nan, count: n), done = [Bool](repeating: false, count: n)
            thrAt = { k in
                if !done[k] { thr[k] = trueAt(appAt(k)); done[k] = true }
                return thr[k]
            }
            // every point is at or above the sea horizon over lowFloor (lowSea), so its threshold is at or above that horizon's: the
            // true altitude climbs with the apparent one, but for the part of a degree it can fall by in an inversion (clearFrom),
            // well within the margin the search for the time starts with
            var lowest: Double? = nil
            lowerBound = {
                if let v = lowest { return v }
                var v = openLadder() != nil ? thrFloor(-.infinity) : -.infinity
                if !v.isFinite { v = lowSea() - refrAt(lowSea()) }
                lowest = v
                return v
            }
        }
        // A ridge is never seen below its geometric elevation less a margin that follows from the air: a ray bending away from the
        // Earth with curvature c over a length L arrives at most c L / 2 under the straight line (terrestrialRefraction's formula
        // at the air's least curvature), and the tracer stops within RAY_TOLERANCE_M of the target. Apparent is then at least
        // max(that, sea horizon).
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
            let straight = geometricElevation(ho, heightM, d, R), low = straight - (bend() * d / 2 + RAY_TOLERANCE_M / d) / DEG
            guard bend() == 0, let sharpest = (kept ?? weakAtm ?? remake()).sharpest() else { return low }
            // Air that bends every ray on the way towards the Earth by at least c lifts the ridge by c L / 2. On the way: no farther
            // under the straight line than the Earth's curve takes it, nor over it than the sharpest bending does, and no steeper
            let over = max(0, sharpest - 1 / R), steep = abs(heightM - ho) / d + max(1 / R, over) * d
            if !(steep < 1) { return low }
            let c = air().minCurvature(min(ho, heightM) - d * d / (8 * R), max(ho, heightM) + over * d * d / 8, steep)
            return max(low, straight + (max(0, c) * (1 - steep * steep) * d / 2 - RAY_MISS_M / d) / DEG)
        }
        var lows = [Double](repeating: .nan, count: n)
        func lowestAt(_ k: Int) -> Double {
            if !apps[order[k]].isNaN { return apps[order[k]] }
            if !lows[k].isNaN { return jsMax(lows[k], leastSea()) }
            let p = profile[order[k]]
            var low: Double
            if let el = p.elevationDeg { low = el } else {
                low = lowestSeen(p.distanceKm ?? .nan, p.heightM ?? .nan)
                for alt in p.alternates ?? [] where alt.count >= 2 { low = jsMax(low, lowestSeen(alt[0], alt[1])) }
            }
            lows[k] = low
            return jsMax(low, leastSea())
        }
        // The higher a ray starts from level up, the steeper it crosses each layer, so the true altitude it leads to climbs with it; but
        // one so near level that a duct above the eye turns it back down is like one aimed below level.
        var climbs: Double? = nil
        func climbDeg() -> Double {
            if let v = climbs { return v }
            let v = max(0, air().trapLimit(ho, 0, R) ?? 0)
            climbs = v
            return v
        }
        var dipped: Double? = nil
        func dip() -> Double {
            if let v = dipped { return v }
            // the medium itself, not a core's copy: what it works out is the same for every spot, and is kept there
            let known = !seaBound().isNaN, sea = known ? seaBound() : lowSea()
            let v = sea < 0 ? -sea * (kept ?? weakAtm ?? remake()).thresholdDip(known ? deepFloor : lowFloor, ho, R) : 0
            dipped = v
            return v
        }
        /// Whether a ridge seen no lower than an altitude surely hides a Sun whose edge is at true altitude `t`: no ray aimed there or
        /// higher leads below t. Looked into for altitudes from `from` up; false where it can't be told.
        func clearFrom(_ t: Double, _ from: Double) -> (Double) -> Bool {
            // every ridge asked about is then clear of the sea horizon
            if aboveSea(from), let l = openLadder() {
                let over = l.clearFrom(t + LEAST_SLACK_DEG, from, climbDeg(), dip(), scale, air())
                return { a in a >= from && a >= over }
            }
            let sea = seaAlt(), over = ladder().clearFrom(t + LEAST_SLACK_DEG, from, climbDeg(), dip(), scale, air())
            // a ridge below seaAlt is seen past floorM's surface, over lowFloor's; its threshold is from a ray of its own (refrAt)
            let overLow = from >= sea || over > sea ? Double.infinity
                : store.ladder(airKey, ho, R, lowSea(), lowFloor, nil).clearFrom(t + THRESHOLD_SLACK_DEG, from, climbDeg(), dip(), scale, air())
            return { a in a >= (a < sea ? overLow : over) }
        }
        /// how far the true altitude can fall between two apparent ones, below level (Medium.fallBelow); the medium itself, as for dip
        var fell: ((Double, Double) -> Double)?? = nil
        func fall() -> ((Double, Double) -> Double)? {
            if let v = fell { return v }
            let v = earlySunImages ? nil : (kept ?? weakAtm ?? remake()).fallBelow(seaBound().isNaN ? lowFloor : deepFloor, ho, R, scale)
            fell = .some(v)
            return v
        }
        /// the rays traced for sureFrom, by apparent altitude, and what thrFloor gives for each
        var sure: [(app: Double, thr: Double)] = []
        /// The least apparent altitude found, at or above `from`, such that every ridge seen at it or higher surely has a threshold above
        /// `top` (infinity: none found), from a few rays (`most` new ones) and no ridge's. From level up the true altitude only climbs
        /// with the apparent one; below it, it can fall by fallBelow, so a ray that leads well above top answers for those up to some way
        /// above it, where the next is traced. `until`: no ridge is seen higher.
        func sureFrom(_ from: Double, _ top: Double, _ until: Double, _ most: Double) -> Double {
            // (where a duct above the eye turns rays aimed above level back down, the ridges are traced)
            guard from.isFinite, climbDeg() == 0, let f = fall() else { return .infinity }
            /// how far up a ray answers for
            func reach(_ ray: (app: Double, thr: Double)) -> Double {
                let spare = ray.thr - top
                if !(spare > 0) { return -.infinity }
                if ray.app >= 0 || f(ray.app, 0) < spare { return .infinity }
                var lo = ray.app, hi = 0.0
                for _ in 0..<12 { let m = (lo + hi) / 2; if f(ray.app, m) < spare { lo = m } else { hi = m } }
                return lo
            }
            var left = most, step = SURE_STEP_DEG, start = from, a = from
            while true {
                // the highest ray at or below a that is known
                let i = sure.lastIndex { $0.app <= a }
                let to = i.map { reach(sure[$0]) } ?? -.infinity
                if !(to > a + SURE_STEP_DEG / 10) {
                    if let i = i, sure[i].app == a {
                        a += step
                        step *= 2
                        start = a
                        if a > until { return .infinity }
                        continue
                    }
                    if left < 1 || sure.count == SURE_RAYS { return .infinity }
                    left -= 1
                    sure.insert((a, thrFloor(a)), at: i.map { $0 + 1 } ?? 0)
                    continue
                }
                if to == .infinity { return start }
                a = to
            }
        }
        return HorizonThresholds(azimuthDeg: azimuthDeg, core: core, lowerBound: lowerBound, apparent: appAt, threshold: thrAt,
                                 lowestSeen: lowestAt, clear: clearFrom,
                                 floor: thrFloor, known: { !apps[order[$0]].isNaN }, sure: sureFrom, dip: dip, climb: climbDeg)
    }

    /// Math.max: NaN if either is NaN.
    @inline(__always) func nanPropagatingMax(_ a: Double, _ b: Double) -> Double { jsMax(a, b) }

    /// `work` for 0..<n, shared out in contiguous runs among up to `cores` cores, each run with its own copy of `atm`
    /// (Medium.sibling); on this thread with `atm` itself when the medium has no copies, or for one item. The results in order,
    /// the same either way.
    static func onCores<T>(_ n: Int, _ atm: Medium, _ cores: Int, _ work: (Medium, Int) -> T) -> [T] {
        let k = n < 2 || atm.sibling(1) == nil ? 1 : min(n, min(cores, ProcessInfo.processInfo.activeProcessorCount))
        if k <= 1 { return (0..<n).map { work(atm, $0) } }
        let results = CoreResults<T>(n), rays = RayWork.current
        withoutActuallyEscaping(work) { work in
            DispatchQueue.concurrentPerform(iterations: k) { c in
                let m = atm.sibling(c)!
                let r = (n * c / k)..<(n * (c + 1) / k)
                RayWork.$current.withValue(rays) { results.put(r, r.map { work(m, $0) }) }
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
                              _ options: VisibleOptions, _ observer: ObserverHeight) -> SunriseRule.Reading {
        let search = eventSearch(date, g, profile, ev, options, observer), jd = search.find(nil, sun)
        let eye = observer.groundM.map { (observer.heightM ?? .nan) - $0 } ?? options.eyeAboveGroundM ?? 0
        if !jd.isFinite { return SunriseRule.Reading(held: jd == Self.heldRay, eye: eye) }
        return reading(search, jd, finished(search, jd), eye: eye)
    }

    /// EventSearch.find's answer for a sunrise not seen where the air held a ray from one of the ridges looked at.
    private static let heldRay = Double.infinity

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
        let corrects = options.inversionCorrection == true && ev == .sunrise && !(checkedAir(date, ev, g, ofSet: observer.ofSet).map(Self.isForecastPath) ?? false)
        return EventSearch(date: date, geo: g, event: ev, options: options, th: horizonThresholds(date, g, profile, ev, observer),
                           sd: getApparentSolarRadius(localDate: date), limb: limb, jdNoon: jdNoon, deltaT: deltaTSettings,
                           corrects: corrects, lead: corrects ? INVERSION_SECONDS : 0,
                           lat: g.getLatitude(), lon: g.getLongitude(), elevation: g.getElevation())
    }

    static func epochMs(_ jd: Double) -> Double { (jd - JD_UNIX_EPOCH) * 86400000 }

    /// The found moment (JD) as epoch ms, with the dawn inversion's correction if asked for.
    private func finished(_ s: EventSearch, _ jd: Double) -> Double {
        if !jd.isFinite { return .nan }
        var ms = Self.epochMs(jd)
        if s.corrects {
            if inversionRamp { ms -= INVERSION_SECONDS * 1000 * inversionWeight(s.date, s.geo, s.th, jd) }
            else if inversionLikely(s.date, s.geo, s.th, jd) { ms -= INVERSION_SECONDS * 1000 }
        }
        return ms
    }

    /// The search for one visible sunrise / sunset over a profile. It uses nothing of the calculator's, so it can run on any thread.
    private struct EventSearch {
        let date: LocalDate, geo: GeoLocation, event: SolarEvent, options: VisibleOptions, th: HorizonThresholds
        let sd: Double, limb: String, jdNoon: Double, deltaT: DeltaTSettings
        /// whether the inversion correction may still bring the found moment forward (finished)
        let corrects: Bool
        /// by how many seconds at most
        var lead: Double
        let lat: Double, lon: Double, elevation: Double

        private func sunTrue(_ sun: SolarCoordinates, _ jd: Double) -> (Double, Double) { ROYSPACalculator.trueAltAz(sun.coords(deltaT, jd), lat, lon, elevation) }

        /// About how far (deg) the horizon stands above the Sun at a moment, for this spot: the least apparent elevation its geometry
        /// allows across the disk (no ridge traced) less the Sun's true altitude. The lower, the sooner the Sun is likely seen from
        /// there. It only orders the spots (fromSet), so it can be this rough.
        func horizonAboveSun(_ core: Int?, _ sun: SolarCoordinates, _ jd: Double) -> Double {
            let (alt, sunAz) = sunTrue(sun, jd), half = sd / max(cos(alt * DEG), 1e-6)
            var least = Double.infinity, nearest = 0, off = Double.infinity
            for (k, a) in th.azimuthDeg.enumerated() {
                let d = abs(((a - sunAz).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
                if d < off { off = d; nearest = k }
                if d <= half { least = min(least, th.lowestAt(k, on: core)) }
            }
            return (least.isFinite ? least : th.lowestAt(nearest, on: core)) - alt
        }

        /// Whether the visible sunrise (sunset) is sure to come no earlier (later) than `last` (JD), told quickly: most spots are ruled
        /// out so in ordinary air. Going back from then (forward, at sunset) minute by minute, the Sun only sinks until its top is
        /// below the lowest threshold, the sea horizon's; in each minute it is no higher than at the minute's end nearer `last`, and its
        /// limb no farther in azimuth than sd / cos(altitude) from its path. If in every minute the top of the disk is below every
        /// threshold along that stretch, the spot is not seen sooner. Each stretch's thresholds come from its lowest apparent elevation
        /// through single rays (thrFloor), at THRESHOLD_LEVEL_DEG steps below it: thresholds climb with the apparent elevation, but for
        /// the dipDeg they can fall by below level in an inversion. Where that doesn't settle it, the points' own thresholds do: of those
        /// not seen high enough for a few rays to answer for them (sureFrom), which in an inversion, where dipDeg is large, is most of
        /// what there is to trace. False whenever this cannot be shown. The whole Sun (limb "full") needs the lowest point of its edge
        /// clear too, straight below its centre, so there it is enough that that point is below them.
        private func cannotBeat(_ core: Int?, _ sun: SolarCoordinates, _ last: Double) -> Bool {
            /// how far above the centre (deg) the point is that must clear the horizon for the Sun to count as seen
            let needed = limb == "full" ? -sd : sd
            let floor0 = th.thrFloor(-.infinity, on: core), dip = th.dipDeg(on: core), climb = th.climbDeg(on: core)
            if !floor0.isFinite { return false }
            let az = th.azimuthDeg, n = az.count, dir = event == .sunrise ? 1.0 : -1.0
            /// the lowest `of` the points from a to b (deg, a <= b) and the one beyond each end
            func least(_ a: Double, _ b: Double, _ of: (Int) -> Double) -> Double {
                if b - a >= 360 { return az.indices.map(of).min()! }
                let a0 = (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360), b0 = a0 + (b - a)
                var lo = 0, hi = n   // the first point at or past a0
                while lo < hi { let m = (lo + hi) >> 1; if az[m] < a0 { lo = m + 1 } else { hi = m } }
                var m = Double.infinity
                for i in (lo - 1)...(lo - 1 + n) {   // from the point before a to the first at or past b, around 360 if need be
                    let turns = i < 0 ? -1 : i / n, j = i - turns * n
                    m = min(m, of(j))
                    if az[j] + 360 * Double(turns) >= b0 { break }
                }
                return m
            }
            var levels: [Int: Double] = [:]
            func floorAt(_ app: Double) -> Double {
                let q = Int((app / THRESHOLD_LEVEL_DEG).rounded(.down))
                if let v = levels[q] { return v }
                // from climb up the true altitude only climbs with the apparent one, whatever the inversion; below it that is for sureFrom
                let climbs = Double(q) * THRESHOLD_LEVEL_DEG >= climb
                if !climbs && (dip == .infinity || dip > 0 && climb == 0) { return -.infinity }
                // below the sea horizon a ray meets the surface: there the sea horizon's threshold, the lowest
                let v = th.thrFloor(Double(q) * THRESHOLD_LEVEL_DEG, on: core)
                levels[q] = !v.isFinite ? floor0 - dip : climbs ? v : v - dip
                return levels[q]!
            }
            let lowest = floor0 - min(dip, COARSE_MARGIN_DEG)   // no threshold is below this
            var (altHi, azHi) = sunTrue(sun, last), k = 1
            while k <= 720 && altHi + sd >= lowest {   // half a day at most
                let (alt, az0) = sunTrue(sun, last - dir * Double(k) / 1440), azLo = az0 + 360 * ((azHi - az0) / 360).rounded()
                let pad = sd / max(cos(max(abs(alt), abs(altHi)) * DEG), 1e-6), a = min(azLo, azHi) - pad, b = max(azLo, azHi) + pad
                // the points' geometry first, which is enough for most and traces nothing; then their rays; then their thresholds
                let top = altHi + needed, low = least(a, b) { th.lowestAt($0, on: core) }
                if !(top < floorAt(low)) {
                    var left = 0
                    let highest = -least(a, b) { if !th.traced($0) { left += 1 }; return -th.lowestAt($0, on: core) }
                    let from = th.sureFrom(low, top, until: highest, most: Double(left) / RIDGES_PER_SURE_RAY, on: core)
                    if !(from <= low) && !(top < floorAt(least(a, b) { th.lowestAt($0, on: core) >= from ? .infinity : th.appAt($0, on: core) }))
                        && !(top < least(a, b) { th.lowestAt($0, on: core) >= from || th.appAt($0, on: core) >= from ? .infinity : th.thrAt($0, on: core) }) { return false }
                }
                altHi = alt; azHi = azLo
                k += 1
            }
            return altHi + sd < lowest
        }

        /// The moment (JD), NaN where the Sun isn't seen to rise / set (heldRay: for the air's holding a ray), or where it can't be better
        /// than `best` (epoch ms, negated for a sunset: smaller is better). `core`, `sun`: see overSpots.
        func find(_ core: Int?, _ sun: SolarCoordinates, best: Double = .infinity) -> Double {
            /// the one point that counts, in semidiameters above the centre; nil: the whole edge
            let single: Double? = limb == "top" ? 1 : limb == "bottom" ? -1 : nil
            let all = limb == "full"
            let fine = (options.stepSeconds ?? 10) / 86400
            let az = th.azimuthDeg, n = az.count
            let maxGap = options.maxGapDeg ?? 10
            func sunTrue(_ jd: Double) -> (Double, Double) { self.sunTrue(sun, jd) }
            /// while set: whether a ridge seen no lower than this surely hides the Sun, up to the time to beat
            var hides: ((Double) -> Bool)? = nil
            func around(_ a: Double) -> Double { (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
            /// the last point at or before an azimuth in [0, 360), around the circle
            func before(_ a: Double) -> Int {
                if a < az[0] || a >= az[n - 1] { return n - 1 }
                var lo = 0, hi = n - 1
                while hi - lo > 1 { let m = (lo + hi) >> 1; if az[m] <= a { lo = m } else { hi = m } }
                return lo
            }
            func thresholdAt(_ a0: Double) -> Double {
                let a = around(a0), lo = before(a), hi = (lo + 1) % n
                let gap = around(az[hi] - az[lo])
                if gap == 0 { return jsMax(th.thrAt(lo, on: core), th.thrAt(hi, on: core)) }
                if gap > maxGap { return .nan }
                if let hides, hides(th.lowestAt(lo, on: core)), hides(th.lowestAt(hi, on: core)) { return .infinity }   // neither need be traced
                let off = around(a - az[lo])
                let tLo = th.thrAt(lo, on: core), tHi = th.thrAt(hi, on: core)
                return tLo + (tHi - tLo) * off / gap
            }
            var outside = false
            /// Whether the Sun counts as seen. Between two neighbouring points the threshold is a straight line, so the point of the
            /// Sun's edge that stands highest over it (the upper edge), or lowest ("full": the lower edge), is known exactly: where the
            /// edge, sd sqrt(1 - (d / half)^2) from the centre at d degrees of azimuth from it, runs parallel to the line; or the nearer
            /// end of the stretch.
            func visible(_ jd: Double) -> Bool {
                let (alt, azi) = sunTrue(jd)
                if let single {
                    let lim = thresholdAt(azi)
                    if lim.isNaN { outside = true }
                    return alt + single * sd >= lim
                }
                let half = min(180, sd / max(cos(alt * DEG), 1e-6))   // half the disk's width in azimuth
                let west = around(azi - half)
                var k = before(west), i = 0
                var at = -half - around(west - az[k])                 // point k's azimuth from the Sun's centre
                while i <= n && at < half {                           // (once around, and the first stretch's rest)
                    let next = (k + 1) % n, gap = around(az[next] - az[k])
                    let from = max(at, -half), to = min(at + gap, half)
                    if to > from {
                        if gap > maxGap { outside = true; if all { return false } }
                        else if let hides, hides(th.lowestAt(k, on: core)), hides(th.lowestAt(next, on: core)) { if all { return false } }   // neither need be traced
                        else {
                            let t = th.thrAt(k, on: core), rise = (th.thrAt(next, on: core) - t) / gap, s = rise * half
                            let d = min(to, max(from, (all ? s : -s) / hypot(sd, s) * half))
                            let edge = sd * max(0, 1 - (d / half) * (d / half)).squareRoot()
                            let clear = alt + (all ? -edge : edge) >= t + rise * (d - at)
                            if clear && !all { return true }
                            if !clear && all { return false }
                        }
                    }
                    at += gap; k = next; i += 1
                }
                return all
            }
            /// The first moment from p (not seen) to q, a step apart, at which the Sun is seen, and one before it at which it is not, with
            /// nothing missed between them; nil: none. Through a gap between ridges the Sun can be seen for less than a step. Its
            /// altitude and azimuth run straight in so short a time, so over each stretch between two points the edge stands highest when
            /// one of the points passes that place of the edge where it runs parallel to the Sun's path (for a single point of the disk,
            /// when it passes a point), or at p or q: those moments are looked at. ("full": only q.)
            func firstSeen(_ p: Double, _ q: Double) -> (Double, Double)? {
                var unseen = p
                if !all {
                    let (alt0, az0) = sunTrue(p), (alt1, az1) = sunTrue(q)
                    let go = around(az1 - az0 + 180) - 180, fwd = go > 0
                    var d = 0.0                                       // that place, from the Sun's centre (deg of azimuth)
                    if single == nil {
                        let half = min(180, sd / max(cos(alt0 * DEG), 1e-6)), w = -(alt1 - alt0) * half / (sd * go)
                        d = half * w / hypot(1, w)
                    }
                    if go != 0 {
                        let start = around(az0 + d)
                        var k = fwd ? (before(start) + 1) % n : before(start)
                        for _ in 0..<n {
                            let f = around(fwd ? az[k] - start : start - az[k]) / abs(go)
                            if !(f < 1) { break }
                            let t = p + (q - p) * f
                            if visible(t) { return (unseen, t) }
                            unseen = t
                            k = (k + (fwd ? 1 : n - 1)) % n
                        }
                    }
                }
                return visible(q) ? (unseen, q) : nil
            }
            let dir = event == .sunrise ? 1.0 : -1.0
            // the latest moment (earliest, for a sunset) at which this one can still be the best
            let last = dir * best / 86400000 + JD_UNIX_EPOCH + dir * (2 * SEARCH_TOLERANCE_S + lead) / 86400
            if best.isFinite && cannotBeat(core, sun, last) { return .nan }
            let minThr = th.lowerBound(on: core)
            let coarse = 5.0 / 1440, margin = COARSE_MARGIN_DEG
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
            if best.isFinite {
                // the Sun climbs (sinks) steadily, so up to then its edge is never higher than then; and the directions it crosses
                let (alt0, az0) = sunTrue(jd), (alt1, az1) = sunTrue(last)
                func turn(_ a: Double) -> Double { ((a - az0).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180 }
                let spare = sd / max(cos(max(abs(alt0), abs(alt1)) * DEG), 1e-6) + maxGap
                let across = (min(0, turn(az1)) - spare)...(max(0, turn(az1)) + spare)
                var from = Double.infinity
                for k in 0..<n where across.contains(turn(az[k])) { from = min(from, th.lowestAt(k, on: core)) }
                hides = th.clearFrom(alt1 + sd, from, on: core)
            }
            var prev = jd
            jd = prev + dir * fine
            var seen: (Double, Double)? = nil
            while dir * (jdNoon - jd) > 0 {
                seen = firstSeen(prev, jd)
                if hides != nil && dir * (jd - last) >= 0 {   // the step that reaches the time to beat
                    guard let s = seen, dir * (s.0 - last) <= 0 else { return .nan }
                    hides = nil
                    seen = firstSeen(prev, jd)                // (past it a ridge ruled out may no longer hide the Sun)
                }
                if seen != nil { break }
                prev = jd
                jd += dir * fine
            }
            guard let seen, !(outside && thresholdAt(sunTrue(seen.1).1).isNaN) else {
                return event == .sunrise && th.held ? ROYSPACalculator.heldRay : .nan
            }
            var a = seen.0, b = jd
            var i = 0
            while i < 30 && abs(b - a) * 86400 > SEARCH_TOLERANCE_S {
                let m = (a + b) / 2
                if visible(m) { b = m } else { a = m }
                i += 1
            }
            return b
        }
    }

    /// Whether air the guardrails accept (`checkedAir`) is a forecast's path profiles. A server climatology path
    /// (source "climatology-…", or a key "srv|climatology…" from data stored before specs carried their source) is not:
    /// a climatology lacks the shallow dawn inversion, so the correction applies to it (the website's _airIsPath).
    private static func isForecastPath(_ spec: AtmosphereSpec) -> Bool {
        if spec.source?.hasPrefix("climatology") == true || spec.key?.hasPrefix("srv|climatology") == true { return false }
        return spec.isPath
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

    func nightHours(_ date: LocalDate, _ g: GeoLocation) -> Double {
        let rise = getUTCSunrise(localDate: date, geoLocation: g, zenith: 90, adjustForElevation: false)
        let set = getUTCSunset(localDate: LocalDate(epochDay: date.epochDay - 1), geoLocation: g, zenith: 90, adjustForElevation: false)
        return ((rise - set).truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
    }

    /// A length no point of a place has a longer night than, hours: at one time of year nights only grow or only shrink with latitude,
    /// so the longest is at one end of it. NaN where the Sun does not rise or set at an end.
    func longestNight(_ date: LocalDate, _ geos: [GeoLocation]) -> Double {
        let south = geos.min { $0.getLatitude() < $1.getLatitude() }!, north = geos.max { $0.getLatitude() < $1.getLatitude() }!
        return jsMax(nightHours(date, south), nightHours(date, north)) + NIGHT_SPARE_HOURS
    }

    private func horizonAtSun(_ g: GeoLocation, _ th: HorizonThresholds, _ jd: Double) -> Double {
        let az = sunTrue(jd, g).1
        var k = 0
        for i in 1..<th.azimuthDeg.count where abs(th.azimuthDeg[i] - az) < abs(th.azimuthDeg[k] - az) { k = i }
        return th.appAt(k)
    }
}
