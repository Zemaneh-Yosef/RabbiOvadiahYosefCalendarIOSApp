// PathAtmosphere.swift — air that varies along the path (website header item 8): weather-model columns at several
// distances along the Sun's azimuth, traced in the vertical plane with steps fitted to the air (createPathAtmosphere,
// rayTracer and the column model buildColumn / columnInto of royzmanim-spa-corrections.js), with the optional sea surface layer.

import Foundation

let SURFACE_Z0H = 1e-4
let PATH_TOP_M = 60000.0
// Over water, rays passing below typical wave-crest height are treated as blocked. Without this the
// "sea horizon" would hinge on the bottom millimetres of air over a perfectly smooth sphere.
let WAVE_CLEARANCE_M = 0.5
/// how far below the surface the sea horizon's probes follow a ray that reaches it (run, clear): enough for its clearance to
/// say how far it missed, near the edge where that matters (a choice)
let CLEAR_DEPTH_M = 50.0
let COL_Z1 = 3000.0, COL_D1 = 2.0, COL_D2 = 20.0, COL_ZEXACT = 3.0
/// The lowest land (m): the Dead Sea shore, about -430
let LOWEST_LAND_M = -440.0
/// The height bands (m) a path medium keeps its least curvature by (minCurvature); a choice, a multiple of COL_D1
let CURVATURE_BAND_M = 100.0
let COL_N1 = Int(COL_Z1 / COL_D1)
let COL_N2 = Int(ceil((PATH_TOP_M + 2000 - COL_Z1) / COL_D2))
/// Heights per page of a column table (a power of two): N and dN/dz side by side, allocated when first written.
let COL_PAGE_BITS = 6, COL_PAGE = 1 << COL_PAGE_BITS

/// ln(vapour pressure) at every level, or nil when no level carries humidity.
func vapourColumn(_ pts: [(z: Double, T: Double)], _ levels: [ProfileLevel]) -> [Double]? {
    let le: [Double] = levels.enumerated().map { (i, l) in
        let e = vapourPressureMb(pts[i].T - 273.15, l.td, l.rh)
        return e > 0 ? log(e) : .nan
    }
    let known = le.indices.filter { le[$0].isFinite }
    if known.isEmpty { return nil }
    return le.indices.map { i in
        let v = le[i]
        if v.isFinite { return v }
        let lo = known.last(where: { $0 < i }), hi = known.first(where: { $0 > i })
        if let lo = lo, let hi = hi { return le[lo] + (le[hi] - le[lo]) * (pts[i].z - pts[lo].z) / (pts[hi].z - pts[lo].z) }
        if let lo = lo { return le[lo] - (pts[i].z - pts[lo].z) / VAPOUR_SCALE_M }
        return le[hi!]
    }
}

/// One column's lazily filled table of N and dN/dz (2 m steps to 3 km, 20 m above), plus its exact model: for what looks through
/// all heights at once (the bounds on how rays bend: minCurvature, fallBelow and the like). The rays themselves use the exact air
/// (RayTracer). Its memory is taken a page of COL_PAGE heights at a time as they are asked for. Height i is at pages[i >> COL_PAGE_BITS][2k] (N) and [2k + 1] (dN/dz), k = i % COL_PAGE; an empty page
/// has no height filled yet, and a page's heights are NaN until written.
final class ColumnTable {
    let size = COL_N1 + COL_N2 + 2
    private var pages: [[Double]]
    let exact: (Double) -> (Double, Double)
    let pieces: ColumnPieces
    /// A bit per step (from height i to i + 1) that holds a level of the profile, where the exact model is used: there the
    /// temperature's slope jumps, and with it dN/dz, which the table would smear over 2 m (up to 24 s of sunrise in a strong
    /// inversion, 0.7 s in recorded forecasts).
    private var bends: [UInt64]
    /// The middle of each layer between two levels no thicker than a step, which sampling by steps can miss.
    private(set) var thin: [Double] = []

    init(pieces: ColumnPieces, exact: @escaping (Double) -> (Double, Double)) {
        self.exact = exact
        self.pieces = pieces
        let levels = pieces.z
        bends = [UInt64](repeating: 0, count: (size + 63) / 64)
        for (j, z) in levels.enumerated() {
            let x = z < COL_Z1 ? z / COL_D1 : Double(COL_N1) + (z - COL_Z1) / COL_D2
            // (a level at one of the table's own heights: the steps on both sides, since that height can have only one of its slopes)
            for i in [ceil(x) - 1, floor(x)] where i >= 0 && i < Double(size) { bends[Int(i) >> 6] |= 1 << UInt64(Int(i) & 63) }
            if j > 0 && z - levels[j - 1] <= (z < COL_Z1 ? COL_D1 : COL_D2) { thin.append((levels[j - 1] + z) / 2) }
        }
        pages = [[Double]](repeating: [], count: (size + COL_PAGE - 1) / COL_PAGE)
    }

    func fill(_ i: Int) {
        let z = i <= COL_N1 ? Double(i) * COL_D1 : COL_Z1 + Double(i - COL_N1) * COL_D2
        let v = exact(z)
        let p = i >> COL_PAGE_BITS, k = (i & (COL_PAGE - 1)) << 1
        if pages[p].isEmpty { pages[p] = [Double](repeating: .nan, count: 2 * COL_PAGE) }
        pages[p][k] = v.0; pages[p][k + 1] = v.1
    }

    /// Whether height i is in the table: a page is NaN until written, rather than a flag per height (~4,500 per table,
    /// allocated whole) (Android 2b9b187). A height whose N is NaN is just worked out again each time, with the same answer.
    @inline(__always) func has(_ i: Int) -> Bool {
        let page = pages[i >> COL_PAGE_BITS]
        return !page.isEmpty && !page[(i & (COL_PAGE - 1)) << 1].isNaN
    }

    /// N at a filled height.
    @inline(__always) func n(_ i: Int) -> Double { pages[i >> COL_PAGE_BITS][(i & (COL_PAGE - 1)) << 1] }
    /// dN/dz at a filled height.
    @inline(__always) func dn(_ i: Int) -> Double { pages[i >> COL_PAGE_BITS][((i & (COL_PAGE - 1)) << 1) + 1] }

    @inline(__always) func bendsIn(_ i: Int) -> Bool { bends[i >> 6] >> UInt64(i & 63) & 1 != 0 }

    /// N and dN/dz at z (columnInto).
    @inline(__always) func at(_ z: Double) -> (Double, Double) {
        if z < COL_ZEXACT { return exact(z) }
        let x = z < COL_Z1 ? z / COL_D1 : Double(COL_N1) + (z - COL_Z1) / COL_D2
        let fi = floor(x)
        let i = Int(fi)
        if i >= COL_N1 + COL_N2 + 1 || bendsIn(i) { return exact(z) }
        if !has(i) { fill(i) }
        if !has(i + 1) { fill(i + 1) }
        let f = x - fi
        let n0 = n(i), d0 = dn(i)
        return (n0 + (n(i + 1) - n0) * f, d0 + (dn(i + 1) - d0) * f)
    }
}

/// The air of one piece of a column: temperature, ln P and (in moist air) ln e at its lower level z and their slopes above it; or the
/// air below the lowest level or above the highest (`outside`).
final class ColumnPiece {
    private let z: Double, T: Double, lp: Double, dT: Double, dlp: Double, le: Double, dle: Double, moist: Bool
    private let outside: Atmosphere?

    init(z: Double, T: Double, lp: Double, dT: Double, dlp: Double, le: Double?, dle: Double) {
        self.z = z; self.T = T; self.lp = lp; self.dT = dT; self.dlp = dlp; self.le = le ?? 0; self.dle = dle
        moist = le != nil; outside = nil
    }

    init(outside: Atmosphere) {
        z = 0; T = 0; lp = 0; dT = 0; dlp = 0; le = 0; dle = 0; moist = false
        self.outside = outside
    }

    /// N and dN/dz at a height by this piece's formula. A height outside the piece gets what the formula gives there: the ray
    /// tracer's trial steps reach past a border.
    @inline(__always) func at(_ height: Double) -> (Double, Double) {
        if let outside { return outside.both(height) }
        let h = height - z, t = T + dT * h, P = exp(lp + dlp * h)
        if !moist {
            let N = REFR_K * P / t
            return (N, N * (dlp - dT / t))
        }
        let e = exp(le + dle * h), N = REFR_K * (P - VAPOUR_BETA * e) / t
        return (N, REFR_K * (P * dlp - VAPOUR_BETA * e * dle) / t - N * dT / t)
    }
}

/// A column's levels (heights z) and the pieces between them; the air below the lowest level and above the highest.
final class ColumnPieces {
    let z: [Double]
    let above: Atmosphere
    private let layers: [ColumnPiece], under: ColumnPiece, over: ColumnPiece
    /// what sets the air above the highest level, exactly (its key is rounded)
    let aboveKey: [UInt64]

    init(z: [Double], T: [Double], lp: [Double], le: [Double]?, below: Atmosphere, above: Atmosphere, aboveKey: [Double]) {
        self.z = z; self.above = above
        self.aboveKey = aboveKey.map { $0.bitPattern }
        // moist: ln e linear in height between levels
        layers = z.indices.dropLast().map { i in
            let dz = z[i + 1] - z[i]
            return ColumnPiece(z: z[i], T: T[i], lp: lp[i], dT: (T[i + 1] - T[i]) / dz, dlp: (lp[i + 1] - lp[i]) / dz,
                               le: le?[i], dle: le.map { ($0[i + 1] - $0[i]) / dz } ?? 0)
        }
        under = ColumnPiece(outside: below); over = ColumnPiece(outside: above)
    }

    /// The k-th piece (-1: below the lowest level; the last: above the highest).
    @inline(__always) func piece(_ k: Int) -> ColumnPiece { k < 0 ? under : k >= layers.count ? over : layers[k] }
}

/// buildColumn: the column model for one profile.
func buildColumn(_ prof: PathProfile, _ surfaceLayer: Bool, _ humidity: Bool, _ latitudeDeg: Double) -> ColumnTable {
    var levels = prof.levels.filter { $0.h.isFinite && $0.t.isFinite && $0.p.isFinite && $0.p > 0 }
    // stable sort by height, as Array.prototype.sort
    levels = levels.enumerated().sorted { $0.element.h != $1.element.h ? $0.element.h < $1.element.h : $0.offset < $1.offset }.map { $0.element }
    var dedup: [ProfileLevel] = []
    for (i, l) in levels.enumerated() where i == 0 || l.h > levels[i - 1].h + 1e-6 { dedup.append(l) }
    levels = dedup
    struct Pt { var z: Double; var T: Double; var lp: Double; var le: Double? }
    var pts = levels.map { Pt(z: $0.h, T: $0.t + 273.15, lp: log($0.p), le: nil) }
    precondition(!pts.isEmpty, "Path profile has no usable levels")
    let vap = humidity ? vapourColumn(pts.map { ($0.z, $0.T) }, levels) : nil
    if let vap = vap { for i in pts.indices { pts[i].le = vap[i] } }
    let s = pts[0]
    if surfaceLayer, prof.water == true, let skin = prof.skinC, skin.isFinite, s.z > 0, s.z <= 10 {
        let GAMMA_D = G0 / 1004.7
        let Ts = skin + 273.15, L = log(1 + s.z / SURFACE_Z0H)
        let dTheta = s.T + GAMMA_D * s.z - Ts
        let low = [0, 0.002, 0.01, 0.03, 0.1, 0.3, 0.7, 1.2].filter { $0 < s.z * 0.95 }.map { z -> Pt in
            let T = Ts + dTheta * log(1 + z / SURFACE_Z0H) / L - GAMMA_D * z
            return Pt(z: z, T: T, lp: s.lp + (s.z - z) * G0 / (R_DRY * (T + s.T) / 2), le: s.le)
        }
        pts = low + pts
    }
    let top = pts[pts.count - 1]
    func eOf(_ q: Pt) -> Double { vap != nil && (q.le?.isFinite ?? false) ? exp(q.le!) : 0 }
    let above = Atmosphere(temperatureC: top.T - 273.15, pressureMb: exp(top.lp), heightM: top.z, vapourMb: eOf(top), latitudeDeg: latitudeDeg)
    let bottom = pts[0]
    let below = Atmosphere(temperatureC: bottom.T - 273.15, pressureMb: exp(bottom.lp), heightM: bottom.z, vapourMb: eOf(bottom), latitudeDeg: latitudeDeg)
    let zs = pts.map { $0.z }
    let pieces = ColumnPieces(z: zs, T: pts.map { $0.T }, lp: pts.map { $0.lp }, le: vap != nil ? pts.map { $0.le! } : nil, below: below, above: above,
                              aboveKey: [top.T, top.lp, top.z, eOf(top), latitudeDeg])
    /// the piece the last height was in (the next is mostly in the same); used under the medium's lock, as the table
    var layer = 0
    let exact: (Double) -> (Double, Double) = { z in
        if z >= top.z { layer = zs.count - 1 } else if z <= bottom.z { layer = -1 } else if !(layer >= 0 && layer < zs.count - 1 && zs[layer] <= z && z < zs[layer + 1]) {
            var lo = 0, hi = zs.count - 1
            while hi - lo > 1 { let m = (lo + hi) >> 1; if zs[m] <= z { lo = m } else { hi = m } }
            layer = lo
        }
        return pieces.piece(layer).at(z)
    }
    return ColumnTable(pieces: pieces, exact: exact)
}

/// The most a step of a ray may be off by itself (radians): of the ray's direction, and of its height as an angle seen from the eye. The
/// Sun climbs at most 15" a second, so 0.01 s of sunrise is 0.15" or 7e-7 rad; a step's error grows along the ray that follows, most in
/// a strong inversion where it skims along a layer (there 1e-10 left 0.3 s, 1e-11 0.03 s). Of 645 times in strong inversions and other
/// hard air, 1e-12 gave each the same as 1e-13 (measured on the website).
let RAY_TOLERANCE = 1e-12
/// RAY_TOLERANCE for the rays that only bound what a vantage point can see (thrFloor), let down past the surface: under half the steps.
/// They led up to 1.1e-3 deg from where RAY_TOLERANCE's did (measured on the website), a ninth of the THRESHOLD_SLACK_DEG those bounds
/// are lowered by. Not for rays that come near the surface.
let BOUND_RAY_TOLERANCE = 1e-9
/// How far (m) a ray held in a duct is followed: about 40 % of the way round the Earth (a choice)
let RAY_REACH_M = 1.6e7
/// How near level (rad) a ray that meets a forecast level counts as running along it, where the air on both sides turns it back to the
/// level: a seventh of the 7e-7 rad that 0.01 s of sunrise is. Stepped across the level instead, it takes the more steps the nearer it
/// is, without end at the level itself.
let ALONG_LEVEL_RAD = 1e-7
/// The least stretch (m) a ray is carried along a level at once; a shorter one is stepped (a choice: it only has to get on)
let ALONG_LEVEL_MIN_M = 1.0
/// The most steps tried for one ray: five times the most any took on the website, a few seconds (a choice)
let RAY_MOST_STEPS = 3_000_000
/// The rest of a ray's way, once it climbs past the last column and above the forecast (skyBend), is looked up between rays this far
/// apart in elevation (deg), by the polynomial through SKY_POINTS of them.
let SKY_STEP_DEG = 0.1, SKY_POINTS = 8

/// A ray took more than RAY_MOST_STEPS. That says nothing about where it leads, unlike NaN: it leads nowhere.
public struct RayWorkError: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "a ray took more than \(RAY_MOST_STEPS) steps" }
}

/// What the rays of one calculation have in common, on whichever cores they are traced: once one runs out of steps the rest are not
/// traced, as the calculation fails whole (ROYSPACalculator.traced).
final class RayWork: @unchecked Sendable {
    @TaskLocal static var current: RayWork?
    let mostSteps: Int
    private let lock = NSLock()
    private var gaveUp = false
    init(mostSteps: Int = RAY_MOST_STEPS) { self.mostSteps = mostSteps }
    var ranOut: Bool { lock.lock(); defer { lock.unlock() }; return gaveUp }
    func giveUp() { lock.lock(); gaveUp = true; lock.unlock() }
}

/// skyBend's rays by the air above the forecast, radius and height, then by their place in steps of SKY_STEP_DEG. The sunrise rule asks
/// for a dozen airs that mostly differ below their top level only, on every core. 64: a choice; each holds some tens of numbers.
final class SkyRays: @unchecked Sendable {
    static let shared = SkyRays()
    private let lock = NSLock()
    private var cache = BoundedCache<[UInt64], [Int: Double]>(limit: 64)
    func known(_ key: [UInt64]) -> [Int: Double] { lock.lock(); defer { lock.unlock() }; return cache.get(key) { [:] } }
    func add(_ key: [UInt64], _ rays: [Int: Double]) {
        lock.lock(); defer { lock.unlock() }
        cache.set(key, cache.get(key) { [:] }.merging(rays) { a, _ in a })
    }
}

// Dormand and Prince's 5(4) pair: the stages' weights (A71...A76 the 5th-order step), and that step less the 4th-order one (E). The
// signs are in the formulas.
private let A31 = 3.0 / 40, A32 = 9.0 / 40
private let A41 = 44.0 / 45, A42 = 56.0 / 15, A43 = 32.0 / 9
private let A51 = 19372.0 / 6561, A52 = 25360.0 / 2187, A53 = 64448.0 / 6561, A54 = 212.0 / 729
private let A61 = 9017.0 / 3168, A62 = 355.0 / 33, A63 = 46732.0 / 5247, A64 = 49.0 / 176, A65 = 5103.0 / 18656
private let A71 = 35.0 / 384, A73 = 500.0 / 1113, A74 = 125.0 / 192, A75 = 2187.0 / 6784, A76 = 11.0 / 84
private let E1 = 71.0 / 57600, E3 = 71.0 / 16695, E4 = 71.0 / 1920, E5 = 17253.0 / 339200, E6 = 22.0 / 525, E7 = 1.0 / 40
private let D1 = 12715105075.0 / 11282082432, D3 = 87487479700.0 / 32700410799, D4 = 10690763975.0 / 1880347072
private let D5 = 701980252875.0 / 199316789632, D6 = 1453857185.0 / 822651844, D7 = 69997945.0 / 29380423

/// Traces rays through columns of air at distances ds (m, ascending) in the vertical plane: height z and elevation b against the
/// ground angle th,
///     dz/dth = r tan b,   db/dth = 1 + (r dN/dz - R dN/dd tan b) / (1 + N),   r = R + z,
/// by Dormand and Prince's 5(4) Runge-Kutta pair (J. Comput. Appl. Math. 6, 1980), whose error estimate sets each step's length
/// (Hairer, Norsett and Wanner, Solving Ordinary Differential Equations I, II.4-II.6: the 0.9, 0.2 and 5 below are theirs).
/// The temperature's slope, and with it the ray's curvature, jumps at every level of the forecast. Steps end on those borders, as van
/// der Werf does (Applied Optics 42, 354, 2003, section 5), and each is worked out with one piece's formulas throughout.
/// marks: distances (m, ascending) steps end at as well. One ray at a time: used under its medium's lock.
final class RayTracer {
    /// The air between two columns, a and b (one: a alone): the borders of their pieces in height, merged, and which piece of each lies
    /// below border i (the last: above them all). from, width: where b's share starts and is whole (m); end: where the cell ends.
    private final class Cell {
        let a: [ColumnPiece], b: [ColumnPiece], one: Bool, zs: [Double], from: Double, width: Double, end: Double
        init(_ a: ColumnPieces, _ b: ColumnPieces, one: Bool, from: Double, width: Double, end: Double) {
            func borders(_ c: ColumnPieces) -> [Double] { c.z + c.above.kinks.filter { $0 > c.z[c.z.count - 1] && $0 < PATH_TOP_M } }
            let zs = Set(borders(a) + borders(b) + [PATH_TOP_M]).sorted()
            func pieces(_ c: ColumnPieces) -> [ColumnPiece] {
                var k = -1
                return ([-Double.infinity] + zs).map { z in
                    while k + 1 < c.z.count && c.z[k + 1] <= z { k += 1 }
                    return c.piece(k)
                }
            }
            self.a = pieces(a); self.b = one ? self.a : pieces(b); self.one = one; self.zs = zs
            self.from = from; self.width = width; self.end = end
        }
    }

    private typealias Slopes = (z: Double, b: Double)
    /// a step as a polynomial in its fraction
    private typealias Polynomial = (Double, Double, Double, Double, Double)

    private let cols: [ColumnPieces], ds: [Double], marks: [Double]
    /// by the column before it, plus one (0: before the first column)
    private var cells: [Cell?]

    /// the ray after its last step: height (m), elevation (rad) and ground distance (m)
    private(set) var height = 0.0, angle = 0.0, distanceM = 0.0
    /// the least height in that step, and the middle of the step (m): the surface under it is the same all along
    private(set) var low = 0.0, lowM = 0.0
    /// whether that step ended on a border of the air's pieces
    private(set) var atBorder = false

    /// the cell the ray is in, the column before it, and the piece of the cell
    private var cell: Cell! = nil, j = 0, piece = 0
    private var R = 0.0, eye = 0.0, th = 0.0, z = 0.0, b = 0.0
    /// the next step's length, and whether the slopes at its start are yet to be worked out
    private var h = 0.0, fresh = true
    private var tolerance = RAY_TOLERANCE
    /// the steps tried since aim, the most that may be, and what is told when they run out
    private var tried = 0, most = RAY_MOST_STEPS, work: RayWork? = nil
    /// the ray's end (rad), and the distances (rad) on the way where a step ends, with the next one's place
    private var end = 0.0, stops: [Double] = [], at = 0
    /// the slopes at the start of the next step
    private var first: Slopes = (0, 0)

    init(_ cols: [ColumnPieces], _ ds: [Double], marks: [Double]) {
        self.cols = cols; self.ds = ds; self.marks = marks
        cells = [Cell?](repeating: nil, count: cols.count + 1)
    }

    private func cellAfter(_ j: Int) -> Cell {
        if let c = cells[j + 1] { return c }
        let one = j < 0 || j == cols.count - 1, a = cols[max(0, j)]
        let made = Cell(a, one ? a : cols[j + 1], one: one, from: one ? 0 : ds[j], width: one ? 1 : ds[j + 1] - ds[j],
                        end: j < 0 ? ds[0] : one ? .infinity : ds[j + 1])
        cells[j + 1] = made
        return made
    }

    @inline(__always) private func slopes(_ c: Cell, _ ka: ColumnPiece, _ kb: ColumnPiece, _ R: Double, _ t: Double, _ y: Double, _ e: Double) -> Slopes {
        let A = ka.at(y)
        var N = A.0, g = A.1, dd = 0.0
        if !c.one {
            let B = kb.at(y), w = (R * t - c.from) / c.width
            dd = (B.0 - A.0) / c.width
            N += (B.0 - A.0) * w; g += (B.1 - A.1) * w
        }
        let r = R + y, tn = tan(e)
        return (r * tn, 1 + (r * g - R * dd * tn) / (1 + N))
    }

    /// the pair's 4th-order interpolant from y0 to y1 as a polynomial in the step's fraction (Hairer et al., II.6)
    private func between(_ k1: Double, _ k3: Double, _ k4: Double, _ k5: Double, _ k6: Double, _ k7: Double, _ y0: Double, _ y1: Double, _ H: Double) -> Polynomial {
        let c2 = y1 - y0, c3 = H * k1 - c2, c4 = c2 - H * k7 - c3
        let half = D3 * k3 - D1 * k1 - D4 * k4
        let c5 = H * (half + D5 * k5 - D6 * k6 + D7 * k7)
        return (y0, c2 + c3, c4 + c5 - c3, -c4 - 2 * c5, c5)
    }

    @inline(__always) private func value(_ p: Polynomial, _ x: Double) -> Double { (((p.4 * x + p.3) * x + p.2) * x + p.1) * x + p.0 }

    /// where p crosses v between from and to: Newton's steps, halving where they leave the bracket
    private func crossing(_ p: Polynomial, _ v: Double, _ from: Double, _ to: Double) -> Double {
        var lo = from, hi = to
        let rising = value(p, hi) > value(p, lo)
        var x = (lo + hi) / 2
        for _ in 0..<60 {
            let y = value(p, x) - v
            if y == 0 { break }
            if (y < 0) == rising { lo = x } else { hi = x }
            let slope = ((4 * p.4 * x + 3 * p.3) * x + 2 * p.2) * x + p.1
            var next = x - y / slope
            if !(next > lo && next < hi) { next = (lo + hi) / 2 }
            if abs(next - x) < 1e-15 { break }                       // (as fine as the fraction can tell)
            x = next
        }
        return x
    }

    private func enter(_ column: Int) {
        j = column; let c = cellAfter(j); cell = c; fresh = true; piece = 0
        while piece < c.zs.count && (c.zs[piece] < z || (c.zs[piece] == z && b >= 0)) { piece += 1 }
    }

    /// A ray from height ho at aDeg above level, over an Earth of radius earthM, as far as distM.
    func aim(_ ho: Double, _ aDeg: Double, _ earthM: Double, _ distM: Double, _ near: NearFloor?, _ tol: Double = RAY_TOLERANCE) {
        tolerance = tol; tried = 0; work = RayWork.current; most = work?.mostSteps ?? RAY_MOST_STEPS
        R = earthM; th = 0; z = ho; eye = ho; b = aDeg * DEG; at = 0
        end = min(distM, RAY_REACH_M) / R
        stops = (near.map { (marks + [$0.m]).sorted() } ?? marks).map { $0 / earthM }
        enter(cols.count == 1 || ds[0] <= 0 ? 0 : -1)
        h = 1                                                      // (a radian: the error estimate brings it down)
    }

    /// How far (rad) a level ray at the border above piece `lower` is held to it, up to `limit`: while it climbs in the air below and
    /// falls in the air above. Between columns both slopes change evenly with the distance. th: not at all.
    private func heldUntil(_ c: Cell, _ lower: Int, _ limit: Double) -> Double {
        /// the slope of a level ray's elevation in a piece
        func slope(_ p: Int, _ t: Double) -> Double { slopes(c, c.a[p], c.b[p], R, t, z, 0).b }
        let below = slope(lower, th), above = slope(lower + 1, th)
        if !(below > 0 && above < 0) { return th }
        let belowEnd = slope(lower, limit), aboveEnd = slope(lower + 1, limit)
        let share = min(1, belowEnd > 0 ? 1 : below / (below - belowEnd), aboveEnd < 0 ? 1 : above / (above - aboveEnd))
        return share == 1 ? limit : th + (limit - th) * share
    }

    /// One step, as far as the first border it meets, or along the border that holds it. False once the ray is at its end, or out of
    /// steps (`height` is then NaN, and the calculation told: RayWork).
    func step() -> Bool {
        atBorder = false
        while at < stops.count && stops[at] <= th { at += 1 }
        while cell.end / R <= th { enter(j + 1) }
        let c = cell!, R = self.R, th = self.th, z = self.z, b = self.b
        let cellEnd = c.end / R, limit = min(end, cellEnd, at < stops.count ? stops[at] : .infinity)
        let floor = piece > 0 ? c.zs[piece - 1] : -.infinity, roof = piece < c.zs.count ? c.zs[piece] : .infinity
        if abs(b) <= ALONG_LEVEL_RAD && (z == roof || z == floor) {
            let to = heldUntil(c, z == roof ? piece : piece - 1, limit)
            if R * (to - th) > ALONG_LEVEL_MIN_M {
                low = z; height = z; lowM = R * (th + to) / 2
                self.th = to; self.b = 0; angle = 0; fresh = true
                distanceM = to == cellEnd ? c.end : R * to
                return to < end
            }
        }
        let ka = c.a[piece], kb = c.b[piece]
        if fresh { first = slopes(c, ka, kb, R, th, z, b); fresh = false }
        let (p1, q1) = first
        var h = self.h, H = 0.0, z1 = 0.0, b1 = 0.0, next = 0.0, whole = false
        var p3 = 0.0, p4 = 0.0, p5 = 0.0, p6 = 0.0, p7 = 0.0, q3 = 0.0, q4 = 0.0, q5 = 0.0, q6 = 0.0, q7 = 0.0
        while true {
            tried += 1
            if tried > most { work?.giveUp(); low = .nan; height = .nan; return false }
            whole = th + h >= limit; H = whole ? limit - th : h
            let (p2, q2) = slopes(c, ka, kb, R, th + H / 5, z + H / 5 * p1, b + H / 5 * q1)
            let y3 = A31 * p1 + A32 * p2, e3 = A31 * q1 + A32 * q2
            (p3, q3) = slopes(c, ka, kb, R, th + H * 3 / 10, z + H * y3, b + H * e3)
            let y4 = A41 * p1 - A42 * p2 + A43 * p3, e4 = A41 * q1 - A42 * q2 + A43 * q3
            (p4, q4) = slopes(c, ka, kb, R, th + H * 4 / 5, z + H * y4, b + H * e4)
            let y5 = A51 * p1 - A52 * p2 + A53 * p3 - A54 * p4, e5 = A51 * q1 - A52 * q2 + A53 * q3 - A54 * q4
            (p5, q5) = slopes(c, ka, kb, R, th + H * 8 / 9, z + H * y5, b + H * e5)
            let y6 = A61 * p1 - A62 * p2 + A63 * p3 + A64 * p4 - A65 * p5, e6 = A61 * q1 - A62 * q2 + A63 * q3 + A64 * q4 - A65 * q5
            (p6, q6) = slopes(c, ka, kb, R, th + H, z + H * y6, b + H * e6)
            let y7 = A71 * p1 + A73 * p3 + A74 * p4 - A75 * p5 + A76 * p6, e7 = A71 * q1 + A73 * q3 + A74 * q4 - A75 * q5 + A76 * q6
            z1 = z + H * y7; b1 = b + H * e7
            (p7, q7) = slopes(c, ka, kb, R, th + H, z1, b1)
            // the 5th-order step less the 4th-order one
            let offZ = H * (E1 * p1 - E3 * p3 + E4 * p4 - E5 * p5 + E6 * p6 - E7 * p7)
            let offB = H * (E1 * q1 - E3 * q3 + E4 * q4 - E5 * q5 + E6 * q6 - E7 * q7)
            // (an error in height moves the ray sideways by its cosine's share, seen from as far as the ray has come)
            let sideways = abs(offZ * cos(b)) / hypot(R * (th + H), z1 - eye)
            // (no number: far too long a step; max would drop one)
            let err: Double = sideways.isNaN || offB.isNaN ? .nan : max(sideways, abs(offB)) / tolerance
            next = err >= 0 ? H * min(5, max(0.2, 0.9 * pow(err, -0.2))) : H * 0.2
            if err <= 1 { break }
            if th + next == th { low = .nan; height = .nan; return false }
            h = next
        }
        low = z
        // where it turns (b passes 0) within the step: one way up to there, the other after it
        let turns = b != 0 && (b < 0) != (b1 < 0), up = b > 0 || (b == 0 && b1 > 0)
        if turns || z1 > roof || z1 < floor {
            let pz = between(p1, p3, p4, p5, p6, p7, z, z1, H), pb = between(q1, q3, q4, q5, q6, q7, b, b1, H)
            let turn = turns ? crossing(pb, 0, 0, 1) : 1, zTurn = turns ? value(pz, turn) : z1
            var to = Double.nan, x = 1.0
            if up ? zTurn > roof : zTurn < floor { to = up ? roof : floor; x = crossing(pz, to, 0, turn) }
            else if turns && (up ? z1 < floor : z1 > roof) { to = up ? floor : roof; x = crossing(pz, to, turn, 1) }
            if turns && turn < x { low = min(low, zTurn) }
            if !to.isNaN {
                lowM = R * (th + H * x / 2)
                self.b = value(pb, x); self.th = th + H * x; self.z = to; piece += to == roof ? 1 : -1; self.h = next; fresh = true
                low = min(low, to); height = to; angle = self.b; distanceM = R * self.th; atBorder = true
                return true
            }
        }
        lowM = R * (th + H / 2)
        let there = whole ? limit : th + H
        self.th = there; self.z = z1; self.b = b1; first = (p7, q7)
        self.h = !whole || next > h ? next : h
        low = min(low, z1); height = z1; angle = b1
        distanceM = there == cellEnd ? c.end : R * there
        return there < end
    }
}
/// createPathAtmosphere: the medium for weather-model columns along the path.
public final class PathMedium: Medium {
    public let key: String
    private let ds: [Double]
    private let tabs: [ColumnTable]
    /// heights in the layers that sampling by steps can miss (ColumnTable.thin), ascending
    private let thin: [Double]
    private let water: [Bool]
    private let anyWater: Bool
    private let warmWater: Bool
    private let dLast: Double
    private let rays: RayTracer
    /// the air past the last column alone: made when a ray first needs it
    private lazy var sky = RayTracer([tabs[tabs.count - 1].pieces], [0], marks: [])
    private var climbSafeFrom: [Double: Double] = [:]
    private var grids: [Double: (z: [Double], m: [[Double]])] = [:]
    private let lock = NSRecursiveLock()
    // what the siblings are built again from (baseKey: the key before the settings' suffixes, the generated one if none was given)
    private let profiles: [PathProfile]
    private let baseKey: String
    private let surfaceLayer: Bool
    private let humidity: Bool
    private let latitudeDeg: Double
    private var siblings: [Int: Medium] = [:]
    private let siblingLock = NSLock()

    private static var nextId = 0
    private static let idLock = NSLock()

    /// - Parameters: profiles columns at increasing distances; key a cache key (unique when omitted);
    ///   surfaceLayer the sea surface layer (default true here; the calculator turns it off unless asked);
    ///   humidity use the levels' td / rh; latitudeDeg surface gravity above / below the levels.
    public init(_ profiles: [PathProfile], key: String? = nil, surfaceLayer: Bool = true, humidity: Bool = false, latitudeDeg: Double = .nan) {
        precondition(!profiles.isEmpty, "No path profiles")
        self.profiles = profiles; self.surfaceLayer = surfaceLayer; self.humidity = humidity; self.latitudeDeg = latitudeDeg
        let sorted = profiles.enumerated().sorted {
            $0.element.distanceKm != $1.element.distanceKm ? $0.element.distanceKm < $1.element.distanceKm : $0.offset < $1.offset
        }.map { $0.element }
        ds = sorted.map { $0.distanceKm * 1000 }
        tabs = sorted.map { buildColumn($0, surfaceLayer, humidity, latitudeDeg) }
        thin = Set(tabs.flatMap { $0.thin }).sorted()
        let moist = humidity && sorted.contains { $0.levels.contains { (($0.td)?.isFinite ?? false) || (($0.rh)?.isFinite ?? false) } }
        water = sorted.map { surfaceLayer && $0.water == true }
        anyWater = water.contains(true)
        // (over water the surface follows the nearest column's, so it changes halfway between two)
        let at = ds
        rays = RayTracer(tabs.map { $0.pieces }, ds, marks: anyWater ? at.indices.dropLast().map { (at[$0 + 1] + at[$0]) / 2 } : [])
        warmWater = surfaceLayer && sorted.contains { p in
            p.water == true && (p.skinC?.isFinite ?? false) && !p.levels.isEmpty && p.skinC! > p.levels[0].t
        }
        dLast = tabs.count == 1 ? -.infinity : ds[ds.count - 1]
        let base: String
        if let key = key { base = key } else {
            PathMedium.idLock.lock(); PathMedium.nextId += 1; let id = PathMedium.nextId; PathMedium.idLock.unlock()
            base = "path|obj\(id)"
        }
        baseKey = base
        self.key = base + (surfaceLayer ? "|sl" : "") + (moist ? "|h" : "") + (latitudeDeg.isFinite ? String(format: "|lat%.2f", latitudeDeg) : "")
    }

    private func safeHeight(_ R: Double) -> Double {
        if let z = climbSafeFrom[R] { return z }
        let t = tabs[tabs.count - 1], rMax = R + COL_Z1 + Double(COL_N2 + 1) * COL_D2
        var i = COL_N1 + COL_N2 + 1
        while i >= 0 {
            if !t.has(i) { t.fill(i) }
            if !(1 + t.n(i) + rMax * t.dn(i) >= 0) { break }
            i -= 1
        }
        let lowest = i + 1
        var z = lowest > COL_N1 + COL_N2 + 1 ? Double.infinity
            : max(COL_ZEXACT, lowest <= COL_N1 ? Double(lowest) * COL_D1 : COL_Z1 + Double(lowest - COL_N1) * COL_D2)
        for h in t.thin {
            let v = t.exact(h)
            if h > z && !(1 + v.0 + rMax * v.1 >= 0) { z = h + COL_D2 }       // (past that layer, thinner than a step)
        }
        climbSafeFrom[R] = z
        return z
    }

    private func clearance(_ d: Double) -> Double {
        var j = 0
        while j < ds.count - 1 && abs(ds[j + 1] - d) < abs(ds[j] - d) { j += 1 }
        return water[j] ? WAVE_CLEARANCE_M : 0
    }

    /// The surface that blocks a ray at ground distance d: the basin floor, else the wave crests over water (0 when no column is over
    /// water, so the nearest-column search is skipped then).
    @inline(__always) private func surfaceAt(_ d: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        var fl = floorM
        if let near = near, d < near.m { fl = near.floorM }
        return fl < 0 ? fl : fl + (anyWater ? clearance(d) : 0)
    }

    /// How much (rad) the direction of a ray still turns, against the ground's own turning, from height z up out of the air, where it
    /// climbs at elevation b (rad). Past the last column and above its levels the air changes only with height, so this depends on z and b
    /// alone, and smoothly on b: rays are traced at a few elevations, and the others lie between them. NaN: too near level or straight up
    /// for that (trace it).
    private func skyBend(_ z: Double, _ b: Double, _ R: Double) -> Double {
        let x = b / DEG / SKY_STEP_DEG, first = Int(floor(x)) - SKY_POINTS / 2 + 1
        if first < 1 || Double(first + SKY_POINTS - 1) * SKY_STEP_DEG >= 90 { return .nan }
        let key = tabs[tabs.count - 1].pieces.aboveKey + [R.bitPattern, z.bitPattern]
        let known = SkyRays.shared.known(key)
        var made: [Int: Double] = [:], sum = 0.0
        for i in first..<(first + SKY_POINTS) {
            var v: Double
            if let old = known[i] { v = old } else {
                let from = Double(i) * SKY_STEP_DEG
                sky.aim(z, from, R, .infinity, nil)
                while sky.step() && sky.height < PATH_TOP_M {}
                v = sky.height >= PATH_TOP_M ? sky.angle - sky.distanceM / R - from * DEG : .nan
                made[i] = v
            }
            // Lagrange's polynomial
            for j in first..<(first + SKY_POINTS) where j != i { v *= (x - Double(j)) / Double(i - j) }
            sum += v
        }
        // (nothing is kept of rays that ran out of steps)
        if !made.isEmpty && RayWork.current?.ranOut != true { SkyRays.shared.add(key, made) }
        return sum
    }

    /// With `clear`, a probe that measures as well: it returns the ray's least clearance above the surface (m), as far as the
    /// probe would trace it, negative for a ray that comes down to it (traced on past it until it turns up again or is
    /// CLEAR_DEPTH_M below it). Negative exactly where the probe gives NaN, and it changes smoothly with aDeg, so the sea horizon
    /// is found in a few rays (seaHorizon). `near`: the surface near the eye, where it differs (see NearFloor).
    /// A ray that turns down where the air no longer changes along the way never leaves it (it is symmetric about its highest point), so
    /// it is not followed further; with `clear`, until it has passed its lowest point after that.
    private func run(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double, _ probe: Bool, _ near: NearFloor? = nil, _ clear: Bool = false,
                     _ tolerance: Double = RAY_TOLERANCE) -> Double {
        // straight up: across every layer squarely, so not bent (and tan b has no value there)
        if aDeg >= 90 { return clear ? .infinity : 0 }
        if RayWork.current?.ranOut == true { return .nan }
        let zSafe = probe || clear ? safeHeight(R) : .infinity
        let last = tabs[tabs.count - 1].pieces, lastTop = last.z[last.z.count - 1]
        /// from here on (m) the air and the surface stay the same
        let evenFrom = max(dLast, near?.m ?? 0)
        var least = Double.infinity
        /// the ray's last elevation that wasn't level, and where the last step ended (m)
        var leaning = aDeg, from = 0.0, turnedDown = false
        rays.aim(ho, aDeg, R, .infinity, near, tolerance)
        while true {
            let going = rays.step(), c = rays.low - surfaceAt(rays.lowM, floorM, near)
            let z = rays.height, b = rays.angle
            if z.isNaN { return .nan }                               // lost, or out of steps
            if clear {
                if c < least { least = c }
                if least < 0 && (b > 0 || c < -CLEAR_DEPTH_M) { return least }
            } else if c < 0 { return .nan }
            if b > 0 && b < 1 && z >= zSafe && rays.distanceM >= dLast { return clear ? least : 0 }
            if z >= PATH_TOP_M { return clear ? least : aDeg - (b - rays.distanceM / R) / DEG }
            // at a border of the air above the forecast (its top, or a layer's of the standard atmosphere)
            if !clear && b > 0 && z >= lastTop && rays.atBorder && rays.distanceM >= dLast {
                let bend = skyBend(z, b, R)
                if !bend.isNaN { return aDeg - (b + bend - rays.distanceM / R) / DEG }
            }
            if from >= evenFrom {
                if leaning > 0 && b < 0 { turnedDown = true }
                if turnedDown && (!clear || (leaning < 0 && b > 0)) { return clear ? least : .nan }
            }
            if b != 0 { leaning = b }
            from = rays.distanceM
            // held by a duct all the way round: it never leaves the air
            if !going { return clear ? least : .nan }
        }
    }

    /// Height (m) at ground distance distM of the ray leaving ho at aDeg; -infinity if it comes down below the floor first.
    /// `near`: the surface near the eye, where it differs (see NearFloor).
    private func rayHeightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        if RayWork.current?.ranOut == true { return -.infinity }
        rays.aim(ho, aDeg, R, distM, near)
        while true {
            if !rays.step() { return distM <= RAY_REACH_M && !rays.height.isNaN ? rays.height : -.infinity }
            if rays.low < (near != nil && rays.lowM < near!.m ? near!.floorM : floorM) { return -.infinity }
        }
    }

    /// Siblings 1, 2, ...: the same air built again (same key, not in the cache), so each has its own scratch state and lazily
    /// filled tables.
    public func sibling(_ i: Int) -> Medium? {
        if i == 0 { return self }
        siblingLock.lock()
        let made = siblings[i]
        siblingLock.unlock()
        if let made = made { return made }
        // built outside the lock: each core builds its own, and they would wait for each other's
        let new = PathMedium(profiles, key: baseKey, surfaceLayer: surfaceLayer, humidity: humidity, latitudeDeg: latitudeDeg)
        siblingLock.lock(); defer { siblingLock.unlock() }
        if let made = siblings[i] { return made }
        siblings[i] = new
        return new
    }

    public func nm1(_ h: Double) -> Double { lock.lock(); defer { lock.unlock() }; return tabs[0].at(h).0 }
    public func dndh(_ h: Double) -> Double { lock.lock(); defer { lock.unlock() }; return tabs[0].at(h).1 }

    public func refraction(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        lock.lock(); defer { lock.unlock() }
        return run(ho, aDeg, R, floorM, false, near)
    }

    public func boundRefraction(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        return run(ho, aDeg, R, floorM, false, nil, false, BOUND_RAY_TOLERANCE)
    }

    public var supportsHeightAt: Bool { true }

    public func heightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double, _ near: NearFloor?) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return rayHeightAt(ho, aDeg, R, distM, floorM, near)
    }

    public func maxCurvature(_ zLo: Double, _ zHi: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        var best = -Double.infinity
        for t in tabs {
            var z = max(0, zLo)
            while z <= zHi {
                let v = t.at(z)
                best = max(best, -v.1 / (1 + v.0))
                z += 2
            }
            for h in thin where h >= max(0, zLo) && h <= zHi {
                let v = t.at(h)
                best = max(best, -v.1 / (1 + v.0))
            }
        }
        return best
    }

    private var sharpestBend: Double? = nil

    /// (looked for once)
    public func sharpest() -> Double? {
        lock.lock(); defer { lock.unlock() }
        if let v = sharpestBend { return v }
        var best = -Double.infinity
        for t in tabs { for z in bendingHeights { let v = t.at(z); best = max(best, -v.1 / (1 + v.0)) } }
        sharpestBend = best
        return best
    }

    /// by band of CURVATURE_BAND_M: the least curvature in it, and the most the refractivity changes along the ground (1/m)
    private var curvatures: [Int: (vertical: Double, along: Double)] = [:]

    /// Taken over whole bands (a wider range gives a lower, still valid, bound), so that a set's spots mostly ask for the same ones.
    public func minCurvature(_ zLo: Double, _ zHi: Double, _ steepest: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        // between two columns the field is their linear mix, so the extremes are at the columns
        var vertical = Double.infinity, along = 0.0
        let lo = Int((zLo / CURVATURE_BAND_M).rounded(.down))
        for k in lo..<max(Int((zHi / CURVATURE_BAND_M).rounded(.up)), lo + 1) {
            let band: (vertical: Double, along: Double)
            if let v = curvatures[k] { band = v } else {
                var least = Double.infinity, most = 0.0
                func look(_ at: Double) {
                    for j in tabs.indices {
                        let v = tabs[j].at(at)
                        least = min(least, -v.1 / (1 + v.0))
                        if j + 1 < tabs.count { most = max(most, abs(tabs[j + 1].at(at).0 - v.0) / (ds[j + 1] - ds[j])) }
                    }
                }
                let from = Double(k) * CURVATURE_BAND_M
                for h in thin where h > from && h < from + CURVATURE_BAND_M { look(h) }
                for i in 0...Int(CURVATURE_BAND_M / COL_D1) { look(from + Double(i) * COL_D1) }
                band = (least, most)
                curvatures[k] = band
            }
            vertical = min(vertical, band.vertical); along = max(along, band.along)
        }
        return vertical - along * steepest
    }

    /// thresholdDip's K by radius: each column's, at bendingHeights
    private var bendings: [Double: [[Double]]] = [:]
    /// every COL_D1 from LOWEST_LAND_M to COL_Z1, and the thin layers'
    private lazy var bendingHeights: [Double] = (thin.filter { $0 > LOWEST_LAND_M && $0 < COL_Z1 }
        + (0...Int((COL_Z1 - LOWEST_LAND_M) / COL_D1)).map { LOWEST_LAND_M + Double($0) * COL_D1 }).sorted()

    private func bendingsOf(_ R: Double) -> [[Double]] {
        if let v = bendings[R] { return v }
        let rows: [[Double]] = tabs.map { t in bendingHeights.map { h in
            let v = t.at(h), k = -v.1 / (1 + v.0) * R
            return k < 1 ? k / (1 - k) : .infinity
        } }
        bendings[R] = rows
        return rows
    }

    /// the last of bendingHeights at or below z
    private func bendingIndex(_ z: Double) -> Int {
        var lo = 0, hi = bendingHeights.count
        while hi - lo > 1 { let m = (lo + hi) >> 1; if bendingHeights[m] <= z { lo = m } else { hi = m } }
        return lo
    }

    /// A ray aimed down turns back up at its lowest point, and just under a layer that bends light more than the air beneath it the
    /// refraction grows faster than the ray is raised. From Bouguer's invariant c = n r cos(a), with m = n r, k = curvature x R and
    /// K = k / (1 - k), the refraction below the eye is 2 x integral of K dm / sqrt(m^2 - c^2). Raising the ray from a to a'
    /// (x^2 = a^2 - a'^2) adds at most 2 V x to it, V the sum of K's rises with height below the eye, and takes off at least twice
    /// the least K there per degree raised; the air above the eye adds at most its largest K per degree. The ray itself rises by at
    /// least x^2 / 2|a|, so the most that can be lost is the largest value of 2 V x - q x^2 / 2|a| for x up to |a|,
    /// q = 1 + 2 least K below - largest K above. Each column is taken as if it filled the path.
    public func thresholdDip(_ zLo: Double, _ ho: Double, _ R: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        let rows = bendingsOf(R), size = rows[0].count, from = bendingIndex(zLo), eye = bendingIndex(ho)
        var most = 0.0
        for K in rows {
            var rises = 0.0, least = K[from], above = 0.0
            for i in stride(from: from + 1, through: eye, by: 1) { if K[i] > K[i - 1] { rises += K[i] - K[i - 1] }; least = min(least, K[i]) }
            for i in eye..<size { above = max(above, K[i]) }
            let q = 1 + 2 * least - above
            if !(q > 0) || !rises.isFinite { return .infinity }
            most = max(most, 2 * rises < q ? 2 * rises * rises / q : 2 * rises - q / 2)
        }
        return most
    }

    /// thresholdDip height by height. A rise dK of K at a height that a ray grazes at angle g below the level adds
    /// 2 dK (sqrt(a^2 - g^2) - sqrt(a'^2 - g^2)) (0 for a square below 0) to the refraction of one raised from a to a'. Where several
    /// columns apply the largest rise of any, at whichever of their g adds most. rate: what else it can lose per degree raised (the air
    /// above the eye), beyond the degree itself.
    public func fallBelow(_ zLo: Double, _ ho: Double, _ R: Double, _ scale: Double) -> ((Double, Double) -> Double)? {
        lock.lock(); defer { lock.unlock() }
        let rows = bendingsOf(R), zs = bendingHeights, from = bendingIndex(zLo), eye = bendingIndex(ho)
        var above = 0.0, least = Double.infinity
        for K in rows {
            for i in stride(from: from, through: eye, by: 1) { least = min(least, K[i]) }
            for i in eye..<K.count { above = max(above, K[i]) }
        }
        let rate = scale * (above - 2 * least) - 1
        if !rate.isFinite { return nil }
        let m0 = tabs.map { (1 + $0.at(ho).0) * (R + ho) }
        /// each rise: 2 dK, and the squares (deg^2) of the least and greatest g; up to the step the eye is in
        var rises: [(dK: Double, g0: Double, g1: Double)] = []
        for i in stride(from: from + 1, through: min(eye + 1, zs.count - 1), by: 1) {
            var d = 0.0
            for K in rows { let rise = K[i] - K[i - 1]; if rise > d { d = rise } else if rise.isNaN { d = .infinity } }
            if !(d > 0) { continue }
            if d == .infinity { return nil }
            // (the rise is somewhere between the two heights)
            var lo = Double.infinity, hi = 0.0
            for c in tabs.indices { for h in [zs[i - 1], zs[i]] {
                let g = 2 * max(0, 1 - (1 + tabs[c].at(h).0) * (R + h) / m0[c]) / (DEG * DEG)
                lo = min(lo, g); hi = max(hi, g)
            } }
            rises.append((2 * scale * d, lo, hi))
        }
        return { a, b in
            let aa = a * a, bb = b * b
            var sum = max(0, rate) * (b - a)
            for r in rises {
                let g = min(max(bb, r.g0), r.g1)
                if g < aa { sum += r.dK * ((aa - g).squareRoot() - (g < bb ? (bb - g).squareRoot() : 0)) }
            }
            return sum
        }
    }

    private func invariantGrid(_ R: Double) -> (z: [Double], m: [[Double]]) {
        if let g = grids[R] { return g }
        var zl: [Double] = []
        var z = LOWEST_LAND_M
        while z < COL_Z1 { zl.append(z); z += COL_D1 }
        z = COL_Z1
        while z <= COL_Z1 + Double(COL_N2) * COL_D2 { zl.append(z); z += COL_D2 }
        let g = (z: zl, m: tabs.map { t in zl.map { h in (1 + t.at(h).0) * (R + h) } })
        grids[R] = g
        return g
    }

    private func gridIndex(_ g: [Double], _ h: Double) -> Int {
        var lo = 0, hi = g.count - 1
        if h <= g[0] { return 0 }
        if h >= g[hi] { return hi }
        while hi - lo > 1 { let k = (lo + hi) >> 1; if g[k] <= h { lo = k } else { hi = k } }
        return lo
    }

    private func gridAt(_ g: [Double], _ m: [Double], _ h: Double) -> Double {
        let k = min(gridIndex(g, h), g.count - 2)
        return m[k] + (m[k + 1] - m[k]) * (h - g[k]) / (g[k + 1] - g[k])
    }

    public var hasTrapLimit: Bool { true }

    public func trapLimit(_ ho: Double, _ aDeg: Double, _ R: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        let g = invariantGrid(R)
        let cosA = cos(aDeg * DEG)
        var top: Double? = nil
        for m in g.m {
            let m0 = gridAt(g.z, m, ho)
            let c = m0 * cosA
            var i = gridIndex(g.z, ho)
            if aDeg < 0 { while i > 0 && m[i - 1] >= c { i -= 1 } }
            var mMin = Double.infinity
            var k = i
            while k < m.count - 1 { if m[k + 1] < m[k] && m[k + 1] < mMin { mMin = m[k + 1] }; k += 1 }
            let cMax = aDeg < 0 ? m0 : c
            if mMin < cMax {
                let lim = acos(min(1, mMin / m0)) / DEG
                top = max(top ?? -.infinity, lim)
            }
        }
        return top
    }

    /// With `near` (see NearFloor) the surface beyond near.m can be above the eye: the lowest ray is then the one that climbs
    /// over it at near.m.
    public func seaHorizon(_ ho: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        lock.lock(); defer { lock.unlock() }
        if ho <= floorM && near == nil { return 0 }
        // Each ray's least clearance above the surface (see run: negative for one that reaches it), and a direction already
        // traced isn't traced again (the bracket loops end on one)
        var seen: [Double: Double] = [:]
        func clr(_ a: Double) -> Double {
            if let v = seen[a] { return v }
            let v = run(ho, a, R, floorM, true, near, true)
            seen[a] = v
            return v
        }
        func blocked(_ a: Double) -> Bool { !(clr(a) >= 0) }
        // bracket around the estimate for an atmosphere like the observer's column, widening if needed
        // (over a surface above the eye: the geometric angle to it at near.m)
        let n0 = 1 + tabs[0].at(floorM).0, no = 1 + tabs[0].at(ho).0
        let above = ho <= floorM
        let est = above ? geometricElevation(ho, floorM, near!.m, R)
            : -acos(min(1, n0 * (R + floorM) / (no * (R + ho)))) / DEG
        let geo = above ? 0 : acos((R + floorM) / (R + ho)) / DEG
        var lo = est - 0.005, hi = est + 0.005
        while blocked(hi) && hi < max(0.5, est + 1) { lo = hi; hi += 0.1 }
        while !blocked(lo) && lo > -2 * geo - 1 { hi = lo; lo -= 0.1 }
        if !blocked(lo) { return lo }                                      // nothing reaches the surface
        // Narrowed to 1e-5 deg (0.04", far below anything visible) by false position on the clearance, which is nearly linear
        // in the angle there (the Illinois variant: an end that stays put has its value halved, so both ends close in), kept
        // 0.45e-5 deg inside the bracket so its last step straddles the edge. Bisection on blocked / clear took ~10 rays from
        // the bracket; this takes ~3-4.
        let tol = 0.45e-5
        var glo = clr(lo), ghi = clr(hi), side = 0
        var it = 0
        while it < 60 && hi - lo > 1e-5 {
            var m = glo.isFinite && ghi.isFinite && ghi != glo ? hi - ghi * (hi - lo) / (ghi - glo) : (lo + hi) / 2
            m = min(hi - tol, max(lo + tol, m))
            if !(m > lo && m < hi) { m = (lo + hi) / 2 }
            if blocked(m) { lo = m; glo = clr(m); if side < 0 { ghi /= 2 }; side = -1 }
            else { hi = m; ghi = clr(m); if side > 0 { glo /= 2 }; side = 1 }
            it += 1
        }
        // Within ~1e-6 deg of the edge a ray's steps can fall either side of its lowest point, so clear and blocked directions
        // alternate there. The horizon and the ray 1e-7 deg above it (where the refraction table starts) must both be clear, or no
        // refraction can be had for it.
        var aHit = hi + 1e-7
        for _ in 0..<50 { if !blocked(aHit) && !blocked(aHit + 1e-7) { break }; aHit += 1e-6 }
        if !warmWater || floorM < 0 { return aHit }
        // trace(ho, a, R): the JS traces these with the default floor, 0
        func trueAlt(_ a: Double) -> Double { let x = run(ho, a, R, 0, false); return x.isNaN ? .infinity : a - x }
        let span = 0.6, n = 16
        let as_ = (0..<n).map { i in aHit + span * pow(Double(i) / Double(n - 1), 2) }
        let vs = as_.map(trueAlt)
        var k = 0
        for i in 1..<n where vs[i] < vs[k] { k = i }
        if k == 0 { return aHit }
        var a = as_[k - 1], b = as_[min(k + 1, n - 1)]
        let gr = (sqrt(5.0) - 1) / 2
        var c = b - gr * (b - a), d = a + gr * (b - a), fc = trueAlt(c), fd = trueAlt(d)
        for _ in 0..<14 {
            if fc < fd { b = d; d = c; fd = fc; c = b - gr * (b - a); fc = trueAlt(c) }
            else { a = c; c = d; fc = fd; d = a + gr * (b - a); fd = trueAlt(d) }
        }
        return (a + b) / 2
    }
}
