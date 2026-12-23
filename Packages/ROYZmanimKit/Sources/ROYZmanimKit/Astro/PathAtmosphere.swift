// PathAtmosphere.swift — air that varies along the path (website header item 8): weather-model columns at several
// distances along the Sun's azimuth, traced with RK4 in the vertical plane (createPathAtmosphere and its column
// model buildColumn / columnInto of royzmanim-spa-corrections.js), with the optional sea surface layer.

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

/// One column's lazily filled table of N and dN/dz (2 m steps to 3 km, 20 m above), plus its exact model. The rays touch
/// about a tenth of its ~4,500 heights, so its memory is taken a page of COL_PAGE heights at a time as they reach them (the
/// website's ColumnTable since 1 December 2026): a whole table was ~70 KB per column, 9 columns per sunrise or sunset, mostly
/// never written. Height i is at pages[i >> COL_PAGE_BITS][2k] (N) and [2k + 1] (dN/dz), k = i % COL_PAGE; an empty page
/// has no height filled yet, and a page's heights are NaN until written.
final class ColumnTable {
    let size = COL_N1 + COL_N2 + 2
    private var pages: [[Double]]
    let exact: (Double) -> (Double, Double)
    /// A bit per step (from height i to i + 1) that holds a level of the profile, where the exact model is used: there the
    /// temperature's slope jumps, and with it dN/dz, which the table would smear over 2 m (up to 24 s of sunrise in a strong
    /// inversion, 0.7 s in recorded forecasts).
    private var bends: [UInt64]
    /// The middle of each layer between two levels no thicker than a step, which sampling by steps can miss.
    private(set) var thin: [Double] = []

    init(levels: [Double], exact: @escaping (Double) -> (Double, Double)) {
        self.exact = exact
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

    /// `at` of two columns at the same height: the place in the table is worked out once.
    @inline(__always) static func both(_ t: ColumnTable, _ u: ColumnTable, _ z: Double) -> ((Double, Double), (Double, Double)) {
        if z >= COL_ZEXACT {
            let x = z < COL_Z1 ? z / COL_D1 : Double(COL_N1) + (z - COL_Z1) / COL_D2
            let fi = floor(x), i = Int(fi)
            if i < COL_N1 + COL_N2 + 1 && !t.bendsIn(i) && !u.bendsIn(i) {
                let f = x - fi
                return (t.between(i, f), u.between(i, f))
            }
        }
        return (t.at(z), u.at(z))
    }

    @inline(__always) private func between(_ i: Int, _ f: Double) -> (Double, Double) {
        let p = i >> COL_PAGE_BITS, k = (i & (COL_PAGE - 1)) << 1
        if k + 2 < 2 * COL_PAGE && !pages[p].isEmpty {
            // both heights on one page
            let v = pages[p].withUnsafeBufferPointer { a in (a[k], a[k + 1], a[k + 2], a[k + 3]) }
            if !v.0.isNaN && !v.2.isNaN { return (v.0 + (v.2 - v.0) * f, v.1 + (v.3 - v.1) * f) }
        }
        if !has(i) { fill(i) }
        if !has(i + 1) { fill(i + 1) }
        let n0 = n(i), d0 = dn(i)
        return (n0 + (n(i + 1) - n0) * f, d0 + (dn(i + 1) - d0) * f)
    }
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
    let moist = vap != nil
    /// the layer the last height was in (the next is mostly in the same); used under the medium's lock, as the table
    var layer = 0
    let exact: (Double) -> (Double, Double) = { z in
        if z >= top.z { return above.both(z) }
        if z <= bottom.z { return below.both(z) }
        var lo = layer, hi = lo + 1
        if !(zs[lo] <= z && z < zs[hi]) {
            lo = 0; hi = zs.count - 1
            while hi - lo > 1 { let m = (lo + hi) >> 1; if zs[m] <= z { lo = m } else { hi = m } }
            layer = lo
        }
        let a = pts[lo], b = pts[hi], dz = b.z - a.z, f = (z - a.z) / dz
        let dT = (b.T - a.T) / dz, dlp = (b.lp - a.lp) / dz
        let T = a.T + dT * f * dz, P = exp(a.lp + dlp * f * dz)
        if !moist {
            let N = REFR_K * P / T
            return (N, N * (dlp - dT / T))
        }
        let dle = (b.le! - a.le!) / dz
        let e = exp(a.le! + dle * f * dz)
        let N = REFR_K * (P - VAPOUR_BETA * e) / T
        return (N, REFR_K * (P * dlp - VAPOUR_BETA * e * dle) / T - N * dT / T)
    }
    return ColumnTable(levels: zs, exact: exact)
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
    /// the two columns the last point was between (the next is mostly between the same)
    private var between = 0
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

    @inline(__always) private func fieldAt(_ z: Double, _ d: Double) -> (Double, Double, Double) {
        if tabs.count == 1 || d <= ds[0] { let v = tabs[0].at(z); return (v.0, v.1, 0) }
        let last = ds.count - 1
        if d >= ds[last] { let v = tabs[last].at(z); return (v.0, v.1, 0) }
        var j = between
        if !(ds[j] < d && d <= ds[j + 1]) { j = 0; while ds[j + 1] < d { j += 1 }; between = j }
        let w = (d - ds[j]) / (ds[j + 1] - ds[j])
        let (a, b) = ColumnTable.both(tabs[j], tabs[j + 1], z)
        return (a.0 + (b.0 - a.0) * w, a.1 + (b.1 - a.1) * w, (b.0 - a.0) / (ds[j + 1] - ds[j]))
    }

    @inline(__always) private func deriv(_ R: Double, _ r: Double, _ th: Double, _ b: Double) -> (Double, Double, Double) {
        let F = fieldAt(r - R, R * th)
        let cb = cos(b), sb = sin(b)
        return (sb, cb / r, cb / r + (F.1 * cb - (R / r) * F.2 * sb) / (1 + F.0))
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

    /// With `clear`, a probe that measures as well: it returns the ray's least clearance above the surface (m) at the ends of
    /// its steps, as far as the probe would trace it, negative for a ray that comes down to it (traced on past it until it
    /// turns up again or is CLEAR_DEPTH_M below it). Negative exactly where the probe gives NaN, and it changes smoothly with
    /// aDeg, so the sea horizon is found in a few rays (seaHorizon). `near`: the surface near the eye, where it differs (see
    /// NearFloor).
    private func run(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double, _ probe: Bool, _ near: NearFloor? = nil, _ clear: Bool = false) -> Double {
        let zSafe = probe || clear ? safeHeight(R) : .infinity
        var least = Double.infinity
        var r = R + ho, th = 0.0, b = aDeg * DEG
        var i = 0
        while i < 200000 && r - R <= PATH_TOP_M {
            let s = min(2000, 80 + 0.3 * (r - R))
            let k1 = deriv(R, r, th, b)
            let k2 = deriv(R, r + s / 2 * k1.0, th + s / 2 * k1.1, b + s / 2 * k1.2)
            let k3 = deriv(R, r + s / 2 * k2.0, th + s / 2 * k2.1, b + s / 2 * k2.2)
            let k4 = deriv(R, r + s * k3.0, th + s * k3.1, b + s * k3.2)
            r += s / 6 * (k1.0 + 2 * k2.0 + 2 * k3.0 + k4.0)
            th += s / 6 * (k1.1 + 2 * k2.1 + 2 * k3.1 + k4.1)
            b += s / 6 * (k1.2 + 2 * k2.2 + 2 * k3.2 + k4.2)
            let fl = near != nil && R * th < near!.m ? near!.floorM : floorM
            let c = r - R - (fl < 0 ? fl : fl + (anyWater ? clearance(R * th) : 0))
            if clear {
                if c < least { least = c }
                if least < 0 && (b > 0 || c < -CLEAR_DEPTH_M) { return least }
            } else if c < 0 { return .nan }
            if b > 0 && b < 1 && r - R >= zSafe && R * th >= dLast { return clear ? least : 0 }
            i += 1
        }
        return clear ? least : aDeg - (b - th) / DEG
    }

    /// Height (m) at ground distance distM of the ray leaving ho at aDeg (RK4, as run); -infinity if it comes down below the floor
    /// first. `near`: the surface near the eye, where it differs (see NearFloor).
    private func rayHeightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        let thEnd = distM / R
        let n = max(16, Int(ceil(distM / 250)))
        let s = distM / cos(aDeg * DEG) / Double(n)
        var r = R + ho, th = 0.0, b = aDeg * DEG
        for _ in 0..<(4 * n) {
            let r0 = r, th0 = th
            let k1 = deriv(R, r, th, b)
            let k2 = deriv(R, r + s / 2 * k1.0, th + s / 2 * k1.1, b + s / 2 * k1.2)
            let k3 = deriv(R, r + s / 2 * k2.0, th + s / 2 * k2.1, b + s / 2 * k2.2)
            let k4 = deriv(R, r + s * k3.0, th + s * k3.1, b + s * k3.2)
            r += s / 6 * (k1.0 + 2 * k2.0 + 2 * k3.0 + k4.0)
            th += s / 6 * (k1.1 + 2 * k2.1 + 2 * k3.1 + k4.1)
            b += s / 6 * (k1.2 + 2 * k2.2 + 2 * k3.2 + k4.2)
            if th >= thEnd { return r0 + (r - r0) * (thEnd - th0) / (th - th0) - R }
            if r - R < (near != nil && R * th < near!.m ? near!.floorM : floorM) { return -.infinity }
        }
        return -.infinity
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
