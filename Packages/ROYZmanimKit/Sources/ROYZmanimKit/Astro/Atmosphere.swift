// Atmosphere.swift — the refraction physics of royzmanim-spa-corrections.js: Sweer's (1938) standard-atmosphere
// horizon, van der Werf's modified US1976 atmosphere with Ciddor refractivity (createAtmosphere), the 1D ray
// tracer (rayRefraction), the sea horizon, terrestrial refraction and the traced terrain elevation
// (terrainElevation with its secant / image searches), and the WGS84 radius of curvature.
// Ported line by line so results match the website's JavaScript.

import Foundation

// MARK: - Constants

let SWEER_A = 0.000277
let ISA_T0 = 288.15, ISA_LAPSE = 0.0065, ISA_EXP = 4.2559
let ISA_RHO11 = pow(216.65 / ISA_T0, ISA_EXP), ISA_H11 = 11000.0, ISA_SCALE_H = 6341.6
let SWEER_TOP_M = 45000.0

let G0 = 9.80665, R_DRY = 287.053
let P_EXP = G0 / (R_DRY * ISA_LAPSE)
let RAY_TOP_M = 90000.0
let WAVELENGTH_UM = 0.574
let SIGMA2 = 1 / (WAVELENGTH_UM * WAVELENGTH_UM)
let REFR_K = 1e-8 * (5792105 / (238.0185 - SIGMA2) + 167917 / (57.362 - SIGMA2)) * 288.15 / 1013.25
let REFR_KW = 1.022e-8 * (295.235 + 2.6422 * SIGMA2 - 0.03238 * pow(SIGMA2, 2) + 0.004028 * pow(SIGMA2, 3)) * 293.15 / 13.33
let VAPOUR_BETA = 1 - REFR_KW / REFR_K
let VAPOUR_LIGHT = 1 - 18.016 / 28.964
let VAPOUR_SCALE_M = 2000.0
let GEOPOTENTIAL_R = 6356766.0
let US76_UPPER: [(Double, Double)] = [(20000, 216.65), (32000, 228.65), (47000, 270.65), (51000, 270.65), (71000, 214.65), (84852, 186.946)]
let US76_TROPOPAUSE_K = 216.65

// MARK: - Sweer (1938)

func isaDensityRatio(_ h: Double) -> Double {
    h <= ISA_H11 ? pow(1 - ISA_LAPSE * h / ISA_T0, ISA_EXP) : ISA_RHO11 * exp(-(h - ISA_H11) / ISA_SCALE_H)
}

func isaDensityGradient(_ h: Double) -> Double {
    h <= ISA_H11 ? ISA_EXP * ISA_LAPSE / ISA_T0 * pow(1 - ISA_LAPSE * h / ISA_T0, ISA_EXP - 1) : isaDensityRatio(h) / ISA_SCALE_H
}

func sweerDip(_ s: Double, _ g: Double, _ R: Double) -> Double {
    let rho0 = isaDensityRatio(g), rho = isaDensityRatio(g + s)
    let mu = 1 + SWEER_A * rho
    let oneMinusX = (s * mu - R * SWEER_A * (rho0 - rho)) / ((R + s) * mu)
    return 2 * asin(sqrt(max(oneMinusX, 0) / 2))
}

func sweerDelta(_ s: Double, _ g: Double, _ R: Double, _ steps: Int = 400) -> Double {
    if s <= 0 { return 0 }
    let ds = sqrt(s) / Double(steps)
    var sum = 0.0
    for i in 0..<steps {
        let u = (Double(i) + 0.5) * ds, z = u * u
        let mu = 1 + SWEER_A * isaDensityRatio(g + z)
        sum += (SWEER_A * isaDensityGradient(g + z) / mu) / tan(sweerDip(z, g, R)) * 2 * u * ds
    }
    return sum
}

/// Sweer's dip and refraction ratio for an observer heightM above a surface groundElevM above sea level.
public func sweerHorizon(_ heightM: Double, _ groundElevM: Double, _ R: Double) -> (dipDeg: Double, refractionRatio: Double) {
    let h = max(0, heightM)
    if h == 0 { return (0, 1) }
    let dInf = sweerDelta(SWEER_TOP_M, groundElevM, R, 800)
    return (sweerDip(h, groundElevM, R) * 180 / Double.pi, (dInf + sweerDelta(h, groundElevM, R)) / dInf)
}

// MARK: - Air properties

/// Surface gravity (m/s^2) at a geodetic latitude, as REF2023.
public func gravityAtLatitude(_ latitudeDeg: Double) -> Double {
    let s = sin(latitudeDeg * DEG), s2 = sin(2 * latitudeDeg * DEG)
    return 9.780356 * (1 + 0.0052885 * s * s - 0.0000059 * s2 * s2)
}

/// Saturation vapour pressure over water (mb), Bolton (1980).
public func saturationVapourMb(_ tC: Double) -> Double {
    6.112 * exp(17.67 * tC / (tC + 243.5))
}

/// Vapour pressure (mb) from a dew point or relative humidity at tC; NaN if neither. Never above saturation.
public func vapourPressureMb(_ tC: Double, _ dewPointC: Double?, _ rhPercent: Double?) -> Double {
    let es = saturationVapourMb(tC)
    if let d = dewPointC, d.isFinite { return min(saturationVapourMb(d), es) }
    if let r = rhPercent, r.isFinite { return min(max(r, 0), 100) / 100 * es }
    return .nan
}

/// Standard-atmosphere pressure (mb) at a height.
public func standardPressure(_ heightM: Double) -> Double {
    1013.25 * pow(1 - ISA_LAPSE * heightM / ISA_T0, P_EXP)
}

// MARK: - The 1D atmosphere (createAtmosphere)

/// Refractivity profile of the modified US1976 atmosphere anchored to one temperature and pressure (JS Atmosphere).
public final class Atmosphere {
    public let T0: Double
    public private(set) var P0: Double = 0
    public private(set) var key: String = ""

    private let pressureMb: Double
    private let heightM: Double
    private let vapourMb: Double
    private let g: Double, gR: Double, Ts: Double, ztp: Double
    private var layers: [(z: Double, T: Double, s: Double, lnP: Double)] = []
    private let moist: Bool
    private var vlLo = 0.0, vlN = 0, vlTab: [Double] = [], vlA = 0.0
    private static let VL_STEP = 20.0

    /// createAtmosphere(temperatureC, pressureMb, heightM, vapourMb, latitudeDeg).
    public init(temperatureC: Double, pressureMb: Double, heightM: Double, vapourMb: Double = 0, latitudeDeg: Double = .nan) {
        self.pressureMb = pressureMb
        self.heightM = heightM
        self.vapourMb = vapourMb
        let g = latitudeDeg.isFinite ? gravityAtLatitude(latitudeDeg) : G0
        self.g = g
        gR = g / R_DRY
        let za = GEOPOTENTIAL_R * heightM / (GEOPOTENTIAL_R + heightM)
        let Ts = temperatureC + 273.15
        self.Ts = Ts
        let T0 = Ts + ISA_LAPSE * za
        self.T0 = T0
        func upperAt(_ z: Double) -> Double {
            if z <= US76_UPPER[0].0 { return US76_UPPER[0].1 }
            for i in 1..<US76_UPPER.count {
                let (z0, t0) = US76_UPPER[i - 1], (z1, t1) = US76_UPPER[i]
                if z <= z1 { return t0 + (t1 - t0) * (z - z0) / (z1 - z0) }
            }
            return US76_UPPER[US76_UPPER.count - 1].1
        }
        let d = max(0, upperAt(za) - Ts)
        var ztp = (T0 - US76_TROPOPAUSE_K + d) / ISA_LAPSE
        var i = 0
        while i < US76_UPPER.count && ztp > US76_UPPER[i].0 {
            let (zb, tb) = US76_UPPER[i]
            let next: (Double, Double)? = i + 1 < US76_UPPER.count ? US76_UPPER[i + 1] : nil
            let s = next.map { ($0.1 - tb) / ($0.0 - zb) } ?? 0
            ztp = (T0 - tb + d + s * zb) / (ISA_LAPSE + s)
            if next == nil || ztp <= next!.0 { break }
            i += 1
        }
        self.ztp = ztp
        let lnPtp = log(pressureMb) + g / (R_DRY * ISA_LAPSE) * log((T0 - ISA_LAPSE * ztp) / Ts)
        var nodes: [(Double, Double)] = [(ztp, T0 - ISA_LAPSE * ztp)]
        for (z, t) in US76_UPPER where z > ztp { nodes.append((z, t - d)) }
        var lnP = lnPtp
        let gR = g / R_DRY
        for k in 0..<nodes.count {
            let (z, T) = nodes[k]
            let next: (Double, Double)? = k + 1 < nodes.count ? nodes[k + 1] : nil
            let s = next.map { ($0.1 - T) / ($0.0 - z) } ?? 0
            layers.append((z, T, s, lnP))
            if let next = next { lnP += s == 0 ? -gR * (next.0 - z) / T : -gR / s * log(next.1 / T) }
        }
        moist = vapourMb > 0
        let p0 = exp(stateZ(0).lnP)
        let baseKey = String(format: "%.4f|%.4f|g%.5f", T0, p0, g)
        if moist {
            vlLo = min(heightM, 0) - 1000
            vlN = Int(ceil((30000 - vlLo) / Atmosphere.VL_STEP))
            vlTab = [Double](repeating: 0, count: vlN + 1)
            var prev = light(vlLo)
            if vlN >= 1 {
                for j in 1...vlN {
                    let cur = light(vlLo + Double(j) * Atmosphere.VL_STEP)
                    vlTab[j] = vlTab[j - 1] + (prev + cur) / 2 * Atmosphere.VL_STEP
                    prev = cur
                }
            }
            vlA = vlAt(heightM)
        }
        P0 = p0
        key = moist ? baseKey + String(format: "|e%.4f@%.1f", vapourMb, heightM) : baseKey
    }

    /// T, ln P (dry hydrostatics), dT/dz, d(ln P)/dz at geopotential height z.
    @inline(__always) func stateZ(_ z: Double) -> (T: Double, lnP: Double, dT: Double, dlnP: Double) {
        if z <= ztp {
            let T = T0 - ISA_LAPSE * z
            return (T, log(pressureMb) + g / (R_DRY * ISA_LAPSE) * log(T / Ts), -ISA_LAPSE, -gR / T)
        }
        var i = layers.count - 1
        while layers[i].z > z { i -= 1 }
        let L = layers[i], T = L.T + L.s * (z - L.z)
        let lnP = L.s == 0 ? L.lnP - gR * (z - L.z) / L.T : L.lnP - gR / L.s * log(T / L.T)
        return (T, lnP, L.s, -gR / T)
    }

    private func vapour(_ h: Double, _ T: Double, _ dTdh: Double) -> (Double, Double) {
        let e = vapourMb * exp(-(h - heightM) / VAPOUR_SCALE_M), tC = T - 273.15, es = saturationVapourMb(tC)
        return es < e ? (es, es * 17.67 * 243.5 / ((tC + 243.5) * (tC + 243.5)) * dTdh) : (e, -e / VAPOUR_SCALE_M)
    }

    private func light(_ h: Double) -> Double {
        let k = GEOPOTENTIAL_R / (GEOPOTENTIAL_R + h)
        let st = stateZ(GEOPOTENTIAL_R * h / (GEOPOTENTIAL_R + h))
        return gR / st.T * VAPOUR_LIGHT * vapour(h, st.T, st.dT * k * k).0 / exp(st.lnP) * k * k
    }

    private func vlAt(_ h: Double) -> Double {
        let x = (h - vlLo) / Atmosphere.VL_STEP
        if x <= 0 { return x * Atmosphere.VL_STEP * light(vlLo) }
        if x >= Double(vlN) { return vlTab[vlN] }
        let i = Int(floor(x))
        return vlTab[i] + (vlTab[i + 1] - vlTab[i]) * (x - Double(i))
    }

    /// [N = n - 1, dN/dh] at height h (m above sea level).
    @inline(__always) public func both(_ h: Double) -> (Double, Double) {
        let k = GEOPOTENTIAL_R / (GEOPOTENTIAL_R + h)
        let st = stateZ(GEOPOTENTIAL_R * h / (GEOPOTENTIAL_R + h))
        if !moist {
            let N = REFR_K * exp(st.lnP) / st.T
            return (N, N * (st.dlnP - st.dT / st.T) * k * k)
        }
        let T = st.T
        let dT = st.dT * k * k, P = exp(st.lnP + vlAt(h) - vlA)
        let (e, de) = vapour(h, T, dT)
        let dP = P * (st.dlnP * k * k + gR / T * VAPOUR_LIGHT * e / P * k * k)
        let N = REFR_K * (P - VAPOUR_BETA * e) / T
        return (N, REFR_K * (dP - VAPOUR_BETA * de) / T - N * dT / T)
    }

    public func nm1(_ h: Double) -> Double { both(h).0 }
    public func dndh(_ h: Double) -> Double { both(h).1 }
}

// MARK: - Media

/// The surface rays come down to near the eye, where it differs from floorM: within `m` metres (ground distance) of the eye
/// rays come down no lower than `floorM`, and the floorM given alongside holds only from there out. The server's floorM
/// (DemHorizonPoint) describes the terrain from its min_km out only, and from a hill that can all be higher than the eye;
/// from the eye it would put every ray underground (JS NearFloor).
public struct NearFloor: Hashable, Sendable {
    public var m: Double
    public var floorM: Double
    public init(m: Double, floorM: Double) { self.m = m; self.floorM = floorM }
}

/// The previous ridge's correction to the one-curvature estimate (traced minus estimate, degrees), which the next ridge's
/// search starts from (terrainElevation). One per run of azimuths, never shared between threads.
public final class RidgeHint {
    public var corr: Double?
    public init(_ corr: Double? = nil) { self.corr = corr }
}

/// The common interface over the 1D atmosphere and the path atmosphere (JS Medium).
public protocol Medium: AnyObject {
    var key: String { get }
    func nm1(_ h: Double) -> Double
    func dndh(_ h: Double) -> Double
    /// Refraction (deg) of the ray leaving ho at apparent altitude aDeg; NaN if it comes down to the floor.
    /// `near`: the surface near the eye, where it differs (see NearFloor).
    func refraction(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double
    /// Apparent altitude (deg, <= 0) of the lowest direction the Sun can be seen in (the sea horizon).
    func seaHorizon(_ ho: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double
    /// Height at ground distance distM of the ray (path media only; nil otherwise).
    func heightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double, _ near: NearFloor?) -> Double?
    /// Sharpest bending of a level ray in [zLo, zHi] (path media only).
    func maxCurvature(_ zLo: Double, _ zHi: Double) -> Double?
    /// The least a ray between those heights bends towards the Earth (1/m), negative where it can bend away (air cooling faster
    /// than about 34 K/km). `steepest`: the sine of the steepest ray asked about, for air that also changes along the ground.
    func minCurvature(_ zLo: Double, _ zHi: Double, _ steepest: Double) -> Double
    /// The steepest ray a duct can still turn back (path media only); nil when none / not supported.
    var hasTrapLimit: Bool { get }
    func trapLimit(_ ho: Double, _ aDeg: Double, _ R: Double) -> Double?
    /// How far the true altitude a ray leads to can fall as the ray is aimed higher, as a part of the angle it is aimed below the
    /// level (0: it only climbs), over a surface at zLo.
    func thresholdDip(_ zLo: Double, _ ho: Double, _ R: Double) -> Double
    var supportsHeightAt: Bool { get }
    /// A medium that gives exactly this one's answers and can be used on another thread at the same time (its own scratch
    /// space and tables), so the work can be shared out among the cores; `i` 0 is this medium itself, and each `i` is made
    /// once and kept. nil: none (the work stays on one thread).
    func sibling(_ i: Int) -> Medium?
}

public extension Medium {
    func sibling(_ i: Int) -> Medium? { nil }
    func refraction(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double) -> Double { refraction(ho, aDeg, R, floorM, nil) }
    func seaHorizon(_ ho: Double, _ R: Double, _ floorM: Double) -> Double { seaHorizon(ho, R, floorM, nil) }
    func heightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double) -> Double? {
        heightAt(ho, aDeg, R, distM, floorM, nil)
    }
}

/// mediumOf(createAtmosphere(...)).
public final class SphericalMedium: Medium {
    public let atm: Atmosphere
    public init(_ atm: Atmosphere) { self.atm = atm }
    public var key: String { atm.key }
    public func nm1(_ h: Double) -> Double { atm.nm1(h) }
    public func dndh(_ h: Double) -> Double { atm.dndh(h) }
    /// A surface above the eye from near.m out (NearFloor): no ray aimed down clears it, and the lowest that does is the
    /// one-curvature estimate of the climb to it at near.m (as this air's terrain points are, see terrainElevation). One below
    /// the eye: its own tangent ray (beyond near.m but for an eye within ~0.1 m of it).
    public func refraction(_ ho: Double, _ aDeg: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        if let near = near, ho <= floorM {
            return aDeg < 0 ? .nan : rayRefraction(atm, ho, aDeg, R, 600, near.floorM)
        }
        return rayRefraction(atm, ho, aDeg, R, 600, floorM)
    }
    public func seaHorizon(_ ho: Double, _ R: Double, _ floorM: Double, _ near: NearFloor?) -> Double {
        guard let near = near, ho <= floorM else { return seaHorizonAltitude(atm, ho, R, floorM) }
        let chord = hypot(near.m, (R + floorM) * cos(near.m / R) - (R + ho))
        return geometricElevation(ho, floorM, near.m, R) + terrestrialRefraction(self, ho, floorM, chord)
    }
    public func heightAt(_ ho: Double, _ aDeg: Double, _ R: Double, _ distM: Double, _ floorM: Double, _ near: NearFloor?) -> Double? { nil }
    public func maxCurvature(_ zLo: Double, _ zHi: Double) -> Double? { nil }
    public func minCurvature(_ zLo: Double, _ zHi: Double, _ steepest: Double) -> Double {
        var least = -atm.dndh(zHi)
        var z = zLo
        while z < zHi { least = min(least, -atm.dndh(z)); z += COL_D1 }
        return least
    }
    public var hasTrapLimit: Bool { false }
    public func trapLimit(_ ho: Double, _ aDeg: Double, _ R: Double) -> Double? { nil }
    public func thresholdDip(_ zLo: Double, _ ho: Double, _ R: Double) -> Double { 0 }
    public var supportsHeightAt: Bool { false }
}

// MARK: - Ray tracing in the 1D atmosphere

/// Total refraction (deg) of the ray leaving ho (m) at apparent altitude aDeg; NaN if it meets the surface first.
public func rayRefraction(_ atm: Atmosphere, _ ho: Double, _ aDeg: Double, _ R: Double, _ steps: Int = 600, _ floorM: Double = 0) -> Double {
    let a = aDeg * DEG, ro = R + ho, Rb = R + floorM
    let k = (1 + atm.nm1(ho)) * ro * cos(a)
    func nr(_ r: Double) -> Double { (1 + atm.nm1(r - R)) * r }
    func g(_ r: Double) -> Double {
        let (N, dN) = atm.both(r - R)
        let n = 1 + N, q = n * r, d = q * q - k * k
        return d > 0 ? -dN / n * k / sqrt(d) : 0
    }
    func seg(_ rb: Double, _ re: Double, _ m: Int) -> Double {
        let du = sqrt(re - rb) / Double(m)
        var s = 0.0
        for i in 0..<m { let u = (Double(i) + 0.5) * du; s += g(rb + u * u) * 2 * u * du }
        return s
    }
    var total: Double
    if a < 0 {
        if nr(Rb) > k { return .nan }
        var lo = Rb, hi = ro
        for _ in 0..<60 { let mid = (lo + hi) / 2; if nr(mid) < k { lo = mid } else { hi = mid } }
        total = 2 * seg(hi, ro, max(60, steps >> 2)) + seg(ro, R + RAY_TOP_M, steps)
    } else {
        total = seg(ro, R + RAY_TOP_M, steps)
    }
    return total / DEG
}

/// Apparent altitude (deg, <= 0) of the sea horizon (or a level floor) for an observer at ho.
public func seaHorizonAltitude(_ atm: Atmosphere, _ ho: Double, _ R: Double, _ floorM: Double = 0) -> Double {
    if ho <= floorM { return 0 }
    return -acos(min(1, (1 + atm.nm1(floorM)) * (R + floorM) / ((1 + atm.nm1(ho)) * (R + ho)))) / DEG
}

/// Ground distance (m) from the eye to where its level horizon over a surface at floorM lies, with rays bent by one curvature,
/// -dn/dh at the mean height of the eye and the floor (as terrestrialRefraction bends them): over an Earth of radius
/// 1 / (1/R - curvature) they are straight, and touch it at Re * acos(Re / (Re + ho - floorM)). 0 when the eye is not above the
/// floor; infinite where the rays bend as sharply as the Earth curves (they never come down to it).
public func floorTangentM(_ atm: Medium, _ ho: Double, _ floorM: Double, _ R: Double) -> Double {
    if !(ho > floorM) { return 0 }
    let inv = 1 / R + atm.dndh((ho + floorM) / 2)
    if !(inv > 0) { return .infinity }
    let re = 1 / inv
    return re * acos(re / (re + ho - floorM))
}

/// Whether the level horizon over a direction's floor counts for its point of the server's horizon (`heightM`, the farthest of it
/// and its alternates `farM` away). The floor is the lowest surface out to the farthest point only: it says nothing of the land
/// beyond, so the level horizon over it (a plain at that height out to wherever its horizon lies) holds only where that surface is
/// known to be there:
///  - the point itself is on the floor: the horizon is that surface (the sea, a lake, a plain);
///  - the floor's horizon lies nearer than the farthest point: a ray to the point would pass beneath it (the far shore across Lake
///    Michigan). A ray traced through the air (`supportsHeightAt`, `terrainRays`) finds that itself: it stops at the surface, and
///    the point's elevation is the surface's edge.
/// A ridge nearer than the floor's horizon (a hill's valley below a nearer ridge) stands as it is seen.
func floorHorizonCounts(_ atm: Medium, _ ho: Double, _ heightM: Double, _ farM: Double, _ floorM: Double, _ R: Double, terrainRays: Bool) -> Bool {
    if !(heightM > floorM) { return true }
    if terrainRays && atm.supportsHeightAt { return false }
    return floorTangentM(atm, ho, floorM, R) <= farM
}

/// Terrestrial refraction (deg): -dn/dh at the mean height times half the path.
public func terrestrialRefraction(_ atm: Medium, _ h1: Double, _ h2: Double, _ pathM: Double) -> Double {
    -atm.dndh((h1 + h2) / 2) * pathM / 2 / DEG
}

/// Geometric elevation angle (deg) of a point at surface distance distM and height targetM, seen from observerM.
public func geometricElevation(_ observerM: Double, _ targetM: Double, _ distM: Double, _ R: Double) -> Double {
    let phi = distM / R, rt = R + targetM
    return atan2(rt * cos(phi) - (R + observerM), rt * sin(phi)) / DEG
}

/// Height (m) at ground distance distM of the ray leaving ho at aDeg through a refractivity field (RK4);
/// -infinity if it comes down below the floor first. field writes N, dN/dz, dN/dd at (z, d). `near`: the surface near the eye,
/// where it differs (see NearFloor).
func rayHeightAt(_ field: (Double, Double, inout (Double, Double, Double)) -> Void, _ ho: Double, _ aDeg: Double,
                 _ R: Double, _ distM: Double, _ floorM: Double = 0, _ near: NearFloor? = nil) -> Double {
    var F = (0.0, 0.0, 0.0)
    var D = (0.0, 0.0, 0.0)
    func deriv(_ r: Double, _ th: Double, _ b: Double) {
        field(r - R, R * th, &F)
        let cb = cos(b), sb = sin(b)
        D = (sb, cb / r, cb / r + (F.1 * cb - (R / r) * F.2 * sb) / (1 + F.0))
    }
    let floor = floorM, thEnd = distM / R
    let n = max(16, Int(ceil(distM / 250)))
    let s = distM / cos(aDeg * DEG) / Double(n)
    var r = R + ho, th = 0.0, b = aDeg * DEG
    for _ in 0..<(4 * n) {
        let r0 = r, th0 = th
        deriv(r, th, b); let r1 = D.0, t1 = D.1, b1 = D.2
        deriv(r + s / 2 * r1, th + s / 2 * t1, b + s / 2 * b1); let r2 = D.0, t2 = D.1, b2 = D.2
        deriv(r + s / 2 * r2, th + s / 2 * t2, b + s / 2 * b2); let r3 = D.0, t3 = D.1, b3 = D.2
        deriv(r + s * r3, th + s * t3, b + s * b3)
        r += s / 6 * (r1 + 2 * r2 + 2 * r3 + D.0)
        th += s / 6 * (t1 + 2 * t2 + 2 * t3 + D.1)
        b += s / 6 * (b1 + 2 * b2 + 2 * b3 + D.2)
        if th >= thEnd { return r0 + (r - r0) * (thEnd - th0) / (th - th0) - R }
        if r - R < (near != nil && R * th < near!.m ? near!.floorM : floor) { return -.infinity }
    }
    return -.infinity
}

/// How a ridge seen through a duct (several images) is handled (setTerrainImageSearch).
public enum TerrainImageSearch: String, Sendable { case auto, scan, off }

/// Apparent elevation (deg) of a terrain point, the ray traced through the medium where it can be (path media).
/// `near`: the surface near the eye (see NearFloor). `hint`: the previous ridge's correction to the one-curvature estimate
/// (traced minus estimate, degrees). Where it is within 0.05 deg (a choice: neighbouring azimuths see much the same air, and
/// a bigger one may be another image) the search starts there, which often lands within the 1 cm the secant stops at on the
/// first ray; this ridge's correction is written back.
public func terrainElevation(_ atm: Medium, _ ho: Double, _ targetM: Double, _ distM: Double, _ R: Double,
                             _ floorM: Double = 0, _ images: TerrainImageSearch = .off, _ near: NearFloor? = nil,
                             _ hint: RidgeHint? = nil) -> Double {
    let geo = geometricElevation(ho, targetM, distM, R)
    let chord = hypot(distM, (R + targetM) * cos(distM / R) - (R + ho))
    let est0 = geo + terrestrialRefraction(atm, ho, targetM, chord)
    let est: Double
    if let h = hint, let c = h.corr, abs(c) <= 0.05 { est = est0 + c } else { est = est0 }
    if !atm.supportsHeightAt { return est }
    let f: (Double) -> Double = { a in atm.heightAt(ho, a, R, distM, floorM, near)! - targetM }
    let slope = distM * DEG
    if images == .scan {
        let sag = distM * distM / (8 * R)
        if let mc = atm.maxCurvature(min(ho, targetM) - sag - 100, max(ho, targetM) + 100), mc > 1 / R {
            let first = firstSolution(f, est, slope)
            return max(highestImage(f, first), first)
        }
    }
    let first = firstSolution(f, est, slope)
    if let h = hint { h.corr = first - est0 }
    if images != .auto || !atm.hasTrapLimit { return first }
    guard let top = atm.trapLimit(ho, first, R) else { return first }
    return scanBetween(f, first, top)
}

func firstSolution(_ f: (Double) -> Double, _ est: Double, _ slope: Double) -> Double {
    var tried: [(Double, Double)] = []
    let g: (Double) -> Double = { a in let v = f(a); tried.append((a, v)); return v }
    if let a = secantElevation(g, est, slope) { return a }
    tried.sort { $0.0 < $1.0 }
    var lo = Double.nan, hi = Double.nan
    if tried.count >= 2 {
        for i in 0..<(tried.count - 1) where tried[i].1 < 0 && !(tried[i + 1].1 < 0) {
            lo = tried[i].0; hi = tried[i + 1].0; break
        }
    }
    if lo.isNaN {
        let bottom = tried[0], top = tried[tried.count - 1]
        if bottom.1 < 0 {
            lo = top.0
            var k = 1
            while k <= 40 && hi.isNaN { if !(f(lo + 0.05) < 0) { hi = lo + 0.05 } else { lo += 0.05 }; k += 1 }
        } else {
            hi = bottom.0
            var k = 1
            while k <= 40 && lo.isNaN { if f(hi - 0.05) < 0 { lo = hi - 0.05 } else { hi -= 0.05 }; k += 1 }
        }
        if lo.isNaN || hi.isNaN { return est }
    }
    while hi - lo > 1e-5 { let m = (lo + hi) / 2; if f(m) < 0 { lo = m } else { hi = m } }
    return hi
}

func secantElevation(_ f: (Double) -> Double, _ est: Double, _ slope: Double) -> Double? {
    var a0 = est, f0 = f(a0)
    var i = 0
    while i < 20 && f0 == -.infinity { a0 += 0.05; f0 = f(a0); i += 1 }
    if f0 == -.infinity { return nil }
    if abs(f0) <= 0.01 { return a0 }                     // the start already meets it to 1 cm
    var a1 = a0 - f0 / slope, f1 = f(a1)
    i = 0
    while i < 8 && abs(f1) > 0.01 {
        let d = f1 - f0
        let a2 = f1.isFinite && d != 0 ? a1 - f1 * (a1 - a0) / d : a1 + 0.01
        a0 = a1; f0 = f1; a1 = a2; f1 = f(a1)
        i += 1
    }
    return f1.isFinite && abs(f1) < 1 ? a1 : nil
}

func highestImage(_ f: (Double) -> Double, _ est: Double) -> Double {
    var start = est
    var k = 0
    while k < 12 && !(f(start) < 0) { start = est - 0.05 * pow(2, Double(k)); k += 1 }
    if !(f(start) < 0) { return est }
    return scanUp(f, start)
}

func scanBetween(_ f: (Double) -> Double, _ lo: Double, _ hi: Double) -> Double {
    var below = Double.nan
    var a = lo + 0.005
    while a <= hi + 0.005 { if f(a) < 0 { below = a }; a += 0.005 }
    if below.isNaN { return lo }
    var l = below, h = below + 0.005
    while h - l > 1e-5 { let m = (l + h) / 2; if f(m) < 0 { l = m } else { h = m } }
    return h
}

func scanUp(_ f: (Double) -> Double, _ start: Double) -> Double {
    var below = start, clear = 0.0
    var a = start + 0.005
    while clear < 0.15 && a < start + 3 {
        if f(a) < 0 { below = a; clear = 0 } else { clear += 0.005 }
        a += 0.005
    }
    var lo = below, hi = below + 0.005
    while hi - lo > 1e-5 { let m = (lo + hi) / 2; if f(m) < 0 { lo = m } else { hi = m } }
    return hi
}

// MARK: - Earth radius

let WGS84_A_KM = 6378.137, WGS84_B_KM = 6356.7523142
let WGS84_E2 = 1 - (WGS84_B_KM * WGS84_B_KM) / (WGS84_A_KM * WGS84_A_KM)

/// Radius of curvature (km) of the WGS84 ellipsoid at a latitude, in an azimuth (default 90: prime vertical).
public func earthRadiusAtLatitude(_ latitudeDeg: Double, _ azimuthDeg: Double = 90) -> Double {
    let sinLat = sin(latitudeDeg * DEG)
    let w = 1 - WGS84_E2 * sinLat * sinLat
    let N = WGS84_A_KM / sqrt(w)
    let M = WGS84_A_KM * (1 - WGS84_E2) / (w * sqrt(w))
    let az = azimuthDeg * DEG
    return 1 / (pow(cos(az), 2) / M + pow(sin(az), 2) / N)
}
