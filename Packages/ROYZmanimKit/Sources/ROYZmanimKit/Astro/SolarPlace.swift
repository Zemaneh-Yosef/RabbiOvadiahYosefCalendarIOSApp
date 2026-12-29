// SolarPlace.swift — the Sun's apparent place (website header item 11): VSOP87D with 412 terms, IAU 2000B
// nutation, the VSOP87-to-FK5 correction, IAU 2006 precession and sidereal time, Delta-T from IERS
// measurements and UT1 - UTC. Ports delta-t.js, nutation.js and the solarPlace / solarCoords /
// meanObliquity / greenwichMeanSiderealTime / equationOfTime functions of royzmanim-spa-corrections.js.

import Foundation

// MARK: - Delta-T (delta-t.js)

public enum DeltaT {
    static let tableStart = 2000.0
    static let tableStep = 0.25
    /// Delta-T (s) every quarter from 2000.0
    static let table: [Double] = [
        63.83, 63.91, 63.98, 64.01, 64.09, 64.16, 64.21, 64.22,
        64.30, 64.37, 64.41, 64.42, 64.47, 64.53, 64.55, 64.54,
        64.57, 64.62, 64.65, 64.64, 64.69, 64.76, 64.80, 64.79,
        64.85, 64.92, 64.99, 65.04, 65.15, 65.25, 65.34, 65.37,
        65.46, 65.54, 65.63, 65.68, 65.78, 65.86, 65.95, 65.98,
        66.07, 66.17, 66.24, 66.24, 66.32, 66.40, 66.47, 66.51,
        66.60, 66.69, 66.77, 66.81, 66.91, 67.03, 67.13, 67.17,
        67.28, 67.39, 67.49, 67.54, 67.64, 67.76, 67.86, 67.95,
        68.10, 68.27, 68.40, 68.46, 68.59, 68.71, 68.82, 68.87,
        68.97, 69.05, 69.11, 69.14, 69.22, 69.30, 69.36, 69.34,
        69.36, 69.41, 69.42, 69.36, 69.36, 69.36, 69.35, 69.29,
        69.29, 69.28, 69.25, 69.19, 69.20, 69.21, 69.22, 69.17,
        69.18, 69.20, 69.19, 69.12, 69.14, 69.15, 69.14, 69.10,
        69.12, 69.13, 69.12,
    ]
    static let tableEnd = tableStart + Double(table.count - 1) * tableStep
    static let tableRate = (table[table.count - 1] - table[0]) / (tableEnd - tableStart)

    /// Espenak and Meeus (2006) polynomials before 2000, s.
    static func espenakMeeus(_ y: Double) -> Double {
        if y >= 1986 && y < 2005 {
            let t = y - 2000
            return 63.86 + t * (0.3345 + t * (-0.060374 + t * (0.0017275 + t * (0.000651814 + t * 0.00002373599))))
        }
        if y >= 1961 && y < 1986 { let t = y - 1975; return 45.45 + 1.067 * t - t * t / 260 - t * t * t / 718 }
        return -20 + 32 * pow((y - 1820) / 100, 2)
    }

    /// Delta-T (TT - UT1) in seconds at a Julian day (UT).
    public static func deltaT(_ jd: Double) -> Double {
        let y = 2000 + (jd - 2451544.5) / 365.25
        if y < tableStart { return espenakMeeus(y) }
        if y >= tableEnd {
            let dy = y - tableEnd
            return table[table.count - 1] + tableRate * dy + 0.0032 * dy * dy
        }
        let x = (y - tableStart) / tableStep, i = Int(floor(x))
        return table[i] + (table[i + 1] - table[i]) * (x - Double(i))
    }

    /// Leap seconds: [Julian day (UTC) from which TAI - UTC holds, TAI - UTC (s)], from 1972.
    static let leapSeconds: [(Double, Double)] = [
        (2441317.5, 10), (2441499.5, 11), (2441683.5, 12), (2442048.5, 13), (2442413.5, 14), (2442778.5, 15),
        (2443144.5, 16), (2443509.5, 17), (2443874.5, 18), (2444239.5, 19), (2444786.5, 20), (2445151.5, 21),
        (2445516.5, 22), (2446247.5, 23), (2447161.5, 24), (2447892.5, 25), (2448257.5, 26), (2448804.5, 27),
        (2449169.5, 28), (2449534.5, 29), (2450083.5, 30), (2450630.5, 31), (2451179.5, 32), (2453736.5, 33),
        (2454832.5, 34), (2456109.5, 35), (2457204.5, 36), (2457754.5, 37),
    ]

    /// UT1 - UTC in seconds: 32.184 s + (TAI - UTC) - Delta-T, kept within +/- 0.9 s; 0 before 1972.
    public static func ut1MinusUtc(_ jd: Double) -> Double {
        if jd < leapSeconds[0].0 { return 0 }
        var i = leapSeconds.count - 1
        while jd < leapSeconds[i].0 { i -= 1 }
        let d = 32.184 + leapSeconds[i].1 - deltaT(jd)
        return max(-0.9, min(0.9, d))
    }
}

// MARK: - Nutation (nutation.js)

public enum Nutation {
    static let turnas = 1296000.0
    static let as2r = Double.pi / 648000

    /// IAU 2000B nutation in longitude and obliquity, arcseconds, at TT Julian centuries from J2000.0.
    public static func nutation(_ jce: Double) -> (dpsi: Double, deps: Double) {
        let t = jce
        let l = (485868.249036 + 1717915923.2178 * t).truncatingRemainder(dividingBy: turnas) * as2r
        let lp = (1287104.79305 + 129596581.0481 * t).truncatingRemainder(dividingBy: turnas) * as2r
        let f = (335779.526232 + 1739527262.8478 * t).truncatingRemainder(dividingBy: turnas) * as2r
        let d = (1072260.70369 + 1602961601.2090 * t).truncatingRemainder(dividingBy: turnas) * as2r
        let om = (450160.398036 - 6962890.5431 * t).truncatingRemainder(dividingBy: turnas) * as2r
        var dp = 0.0, de = 0.0
        let c = NutationData.terms
        var i = NutationData.termCount - 1
        while i >= 0 {   // smallest terms first
            let o = 11 * i
            let arg = c[o] * l + c[o + 1] * lp + c[o + 2] * f + c[o + 3] * d + c[o + 4] * om
            let s = sin(arg), k = cos(arg)
            dp += (c[o + 5] + c[o + 6] * t) * s + c[o + 7] * k
            de += (c[o + 8] + c[o + 9] * t) * k + c[o + 10] * s
            i -= 1
        }
        return (dp * 1e-7 - 0.000135, de * 1e-7 + 0.000388)
    }
}

// MARK: - The Sun's apparent place

/// How the calculator turns the clock's UTC into TT and UT1 (SPACalculator's ΔT settings).
public struct DeltaTSettings: Hashable, Sendable {
    public var apply: Bool
    public var override: Double?
    public init(apply: Bool = true, override: Double? = nil) { self.apply = apply; self.override = override }
}

enum SolarPlace {
    /// SPACalculator.sumSeries: Σn (Σi A cos(B + C tau)) tau^n, in 1e-8 of the unit.
    static func sumSeries(_ series: [[Double]], _ tau: Double) -> Double {
        var total = 0.0, tauPow = 1.0
        for terms in series {
            var sum = 0.0
            var i = 0
            while i < terms.count {
                sum += terms[i] * cos(terms[i + 1] + terms[i + 2] * tau)
                i += 3
            }
            total += sum * tauPow
            tauPow *= tau
        }
        return total / 1.0e8
    }

    /// UT1 - UTC (s) the calculator applies (0 with Delta-T off).
    static func dut1(_ s: DeltaTSettings, _ jdUT: Double) -> Double {
        s.apply ? DeltaT.ut1MinusUtc(jdUT) : 0
    }

    /// TT Julian centuries from J2000.0 for a UTC Julian day.
    static func julianCenturiesTT(_ s: DeltaTSettings, _ jdUT: Double) -> Double {
        let dt = s.apply ? (s.override ?? DeltaT.deltaT(jdUT)) : 0
        return (jdUT + (dt + dut1(s, jdUT)) / 86400 - 2451545) / 36525
    }

    /// IAU 2006 mean obliquity of the ecliptic (arcsec).
    static func meanObliquity(_ t: Double) -> Double {
        84381.406 + t * (-46.836769 + t * (-0.0001831 + t * (0.0020034 + t * (-0.000000576 - t * 0.0000000434))))
    }

    /// IAU 2006 Greenwich mean sidereal time (deg).
    static func greenwichMeanSiderealTime(_ jdUT: Double, _ t: Double) -> Double {
        let era = 360 * (0.7790572732640 + 0.00273781191135448 * (jdUT - 2451545) + jdUT.truncatingRemainder(dividingBy: 1)).truncatingRemainder(dividingBy: 1)
        return era + (0.014506 + t * (4612.156534 + t * (1.3915817 + t * (-0.00000044 + t * (-0.000029956 - t * 0.0000000368))))) / 3600
    }

    /// [RA, declination, true obliquity, equation of the equinoxes (deg), distance (AU), apparent longitude].
    static func solarPlace(_ s: DeltaTSettings, _ jdUT: Double) -> [Double] {
        let t = julianCenturiesTT(s, jdUT), tau = t / 10
        let radius = sumSeries(VSOP87Earth.r, tau)
        var theta = sumSeries(VSOP87Earth.l, tau) / DEG + 180
        var beta = -sumSeries(VSOP87Earth.b, tau) / DEG
        let lp = (theta - 1.397 * t - 0.00031 * t * t) * DEG
        theta += (-0.09033 - 0.300405 * t) / 3600
        beta += 0.03916 / 3600 * (cos(lp) - sin(lp))
        let (dpsi, deps) = Nutation.nutation(t)
        let eps = (meanObliquity(t) + deps) / 3600 * DEG
        let lambda = (theta + (dpsi - 20.4898 / radius) / 3600) * DEG
        let b = beta * DEG
        let alpha = atan2(sin(lambda) * cos(eps) - tan(b) * sin(eps), cos(lambda)) / DEG
        let delta = asin(sin(b) * cos(eps) + cos(b) * sin(eps) * sin(lambda)) / DEG
        return [alpha.wrappedDegrees, delta, eps / DEG, dpsi / 3600 * cos(eps), radius, (lambda / DEG).wrappedDegrees]
    }
}

/// The per-day interpolated solar coordinates (royzmanim-spa-corrections.js solarCoords): the full place at 0h UT of
/// the five nearest days, interpolated with Meeus 3.8. Holds caches; not thread-safe on its own (the calculator locks).
final class SolarCoordinates {
    private var nodes = BoundedCache<String, [Double]>(limit: 32)
    private var days = BoundedCache<String, [Double]>(limit: 16)

    init() {}
    /// The same, with what the other has worked out so far, for use on another thread.
    init(copying other: SolarCoordinates) { nodes = other.nodes; days = other.days }

    /// [RA, declination, true obliquity, apparent Greenwich sidereal time (deg), distance (AU), apparent longitude].
    func coords(_ s: DeltaTSettings, _ jdUT: Double) -> [Double] {
        let n0 = (jdUT - 0.5).rounded() + 0.5, n = jdUT - n0
        let key = s.apply ? (s.override.map { "\($0)" } ?? "iers-ut1") : "none"
        let c = days.get("\(n0)|\(key)") {
            let y = [-2.0, -1, 0, 1, 2].map { k in nodes.get("\(n0 + k)|\(key)") { SolarPlace.solarPlace(s, n0 + k) } }
            var out = [Double](repeating: 0, count: 30)
            for i in 0..<6 {
                let angle = i == 0 || i == 5
                let d = (0..<4).map { k -> Double in
                    angle ? (y[k + 1][i] - y[k][i] + 540).truncatingRemainder(dividingBy: 360) - 180 : y[k + 1][i] - y[k][i]
                }
                let A = d[0], B = d[1], C = d[2], D = d[3]
                let E = B - A, F = C - B, G = D - C, H = F - E, J = G - F
                out[5 * i] = y[2][i]
                out[5 * i + 1] = (B + C) / 2
                out[5 * i + 2] = F / 2
                out[5 * i + 3] = (H + J) / 12
                out[5 * i + 4] = (J - H) / 24
            }
            return out
        }
        let n2 = n * n, m = n * (n2 - 1), q = n2 * (n2 - 1)
        func at(_ i: Int) -> Double { c[5 * i] + n * c[5 * i + 1] + n2 * c[5 * i + 2] + m * c[5 * i + 3] + q * c[5 * i + 4] }
        let gast = SolarPlace.greenwichMeanSiderealTime(jdUT + SolarPlace.dut1(s, jdUT) / 86400, SolarPlace.julianCenturiesTT(s, jdUT)) + at(3)
        return [(at(0)).wrappedDegrees, at(1), at(2), gast.wrappedDegrees, at(4), (at(5)).wrappedDegrees]
    }

    /// Equation of time in minutes (Meeus 28.1) from the apparent place.
    func equationOfTime(_ s: DeltaTSettings, _ jdUT: Double) -> Double {
        let sc = coords(s, jdUT)
        let alpha = sc[0], eps = sc[2]
        let jce = SolarPlace.julianCenturiesTT(s, jdUT), jme = jce / 10
        let l0 = 280.4664567 + jme * (360007.6982779 + jme * (0.03032028 + jme * (1.0 / 49931 - jme * (1.0 / 15300 + jme / 2000000))))
        let e = l0.wrappedDegrees - 0.0057183 - alpha + Nutation.nutation(jce).dpsi / 3600 * cos(eps * DEG)
        return (((e + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180) * 4
    }
}

/// A small insertion-ordered cache that drops its oldest entry when full (the JS `Cache` class).
struct BoundedCache<K: Hashable, V> {
    private var map: [K: V] = [:]
    private var order: [K] = []
    /// May only grow.
    var limit: Int
    init(limit: Int) { self.limit = limit }

    mutating func get(_ k: K, _ make: () -> V) -> V {
        if let v = map[k] { return v }
        let v = make()
        if map[k] == nil {
            if map.count >= limit, !order.isEmpty { map.removeValue(forKey: order.removeFirst()) }
            order.append(k)
        }
        map[k] = v
        return v
    }

    mutating func set(_ k: K, _ v: V) { map[k] = nil; order.removeAll { $0 == k }; _ = get(k) { v } }

    mutating func removeAll() { map.removeAll(); order.removeAll() }
}
