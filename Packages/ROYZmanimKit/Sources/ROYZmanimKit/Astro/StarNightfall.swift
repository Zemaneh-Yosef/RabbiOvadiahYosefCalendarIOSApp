// StarNightfall.swift — star-nightfall.js: nightfall by the stars (A. Taylor's halakhic_calc model, with the website's
// two fixes and the haze from data) and the haze delay ZmanimCalendar adds to Tzet by degrees.

import Foundation

public enum StarNightfall {
    static let RAYLEIGH_K = 0.1066
    static let OZONE_K = 0.031
    static let AOD_TO_K = 2.5 * (1 / log(10.0))            // 2.5 * Math.LOG10E
    static let NATURAL_SKY_CDM2 = 1.7e-4
    static let MIN_ALT_DEG = 10.0
    static let EARTH_R_M = 6371000.0
    static let ARCSEC = DEG / 3600

    /// The Moon's topocentric RA / Dec of date (deg) and phase angle (deg) at an epoch-ms instant (MoonSource).
    public typealias MoonSource = @Sendable (Double) -> (raDeg: Double, decDeg: Double, phaseAngleDeg: Double)?

    /// NightfallOptions: aod (550 nm); skyAod the one the twilight sky is figured with (default aod); blpCdM2 light
    /// pollution (cd/m^2); stars 'medium' (default) or 'small'; together three within nearDeg (default: small stars);
    /// elevationM observer height (airmass, gases); marginMag (default 1.0); moon (default none).
    public struct Options {
        public var aod: Double
        public var skyAod: Double?
        public var blpCdM2: Double?
        public var stars: StarClass?
        public var together: Bool?
        public var nearDeg: Double?
        public var elevationM: Double?
        public var marginMag: Double?
        public var moon: MoonSource?
        public init(aod: Double, skyAod: Double? = nil, blpCdM2: Double? = nil, stars: StarClass? = nil, together: Bool? = nil,
                    nearDeg: Double? = nil, elevationM: Double? = nil, marginMag: Double? = nil, moon: MoonSource? = nil) {
            self.aod = aod; self.skyAod = skyAod; self.blpCdM2 = blpCdM2; self.stars = stars; self.together = together
            self.nearDeg = nearDeg; self.elevationM = elevationM; self.marginMag = marginMag; self.moon = moon
        }
    }

    /// 'none' | 'modeled' | 'at-least' | 'at-most' | 'unresolved' (HazeDelayStatus).
    public enum HazeDelayStatus: String, Codable, Sendable { case none, modeled, atLeast = "at-least", atMost = "at-most", unresolved }

    public struct HazeDelay: Hashable, Sendable {
        public var ms: Double
        public var status: HazeDelayStatus
    }

    // MARK: The Sun (the website's ROYSPACalculator place, default settings)

    private static let lock = NSRecursiveLock()
    private static let sunCoords = SolarCoordinates()
    private static var sunJd = Double.nan
    private static var sunLast: [Double] = [0, 0, 0, 0, 1, 0]

    static func sunAt(_ jd: Double) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        if jd != sunJd { sunLast = sunCoords.coords(DeltaTSettings(), jd); sunJd = jd }
        return sunLast
    }

    static func jdOf(_ ms: Double) -> Double { ms / 86400000 + 2440587.5 }

    static func lst(_ sun: [Double], _ lonDeg: Double) -> Double { ((sun[3] + lonDeg).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }

    static func sunHorizontal(_ jd: Double, _ latDeg: Double, _ lonDeg: Double) -> (Double, Double) {
        let sun = sunAt(jd)
        let (alt, az) = altAz(sun[0], sun[1], lst(sun, lonDeg), latDeg)
        return (alt - 8.794 / 3600 / sun[4] * cos(alt * DEG), az)
    }

    static func altAz(_ raDeg: Double, _ decDeg: Double, _ lstDeg: Double, _ latDeg: Double) -> (Double, Double) {
        let H = (lstDeg - raDeg) * DEG, d = decDeg * DEG, p = latDeg * DEG
        let sinAlt = sin(p) * sin(d) + cos(p) * cos(d) * cos(H)
        let az = atan2(-cos(d) * sin(H), sin(d) * cos(p) - cos(d) * sin(p) * cos(H))
        return (asin(max(-1, min(1, sinAlt))) / DEG, ((az / DEG).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))
    }

    // MARK: Apparent places of the stars

    typealias M3 = [[Double]]
    static func apply(_ m: M3, _ v: [Double]) -> [Double] { m.map { r in r[0] * v[0] + r[1] * v[1] + r[2] * v[2] } }
    static func mul(_ a: M3, _ b: M3) -> M3 { a.map { r in (0..<3).map { j in r[0] * b[0][j] + r[1] * b[1][j] + r[2] * b[2][j] } } }
    static func rotX(_ a: Double) -> M3 { [[1, 0, 0], [0, cos(a), sin(a)], [0, -sin(a), cos(a)]] }
    static func rotY(_ a: Double) -> M3 { [[cos(a), 0, -sin(a)], [0, 1, 0], [sin(a), 0, cos(a)]] }
    static func rotZ(_ a: Double) -> M3 { [[cos(a), sin(a), 0], [-sin(a), cos(a), 0], [0, 0, 1]] }

    /// [ra, dec, mag] of date for J2000 catalogue stars [ra, dec, mag, pmRa cos dec, pmDec].
    static func apparentStars(_ stars: [[Double]], _ jd: Double) -> [[Double]] {
        let t = (jd + DeltaT.deltaT(jd) / 86400 - 2451545) / 36525, years = 100 * t
        let zeta = (2.650545 + t * (2306.083227 + t * (0.2988499 + t * (0.01801828 + t * (-0.000005971 - t * 0.0000003173))))) * ARCSEC
        let z = (-2.650545 + t * (2306.077181 + t * (1.0927348 + t * (0.01826837 + t * (-0.000028596 - t * 0.0000002904))))) * ARCSEC
        let theta = t * (2004.191903 + t * (-0.4294934 + t * (-0.04182264 + t * (-0.000007089 - t * 0.0000001274)))) * ARCSEC
        let (dpsi, deps) = Nutation.nutation(t)
        let sun = sunAt(jd), eps = sun[2] * DEG
        let m = mul(mul(rotX(-eps), mul(rotZ(-dpsi * ARCSEC), rotX(eps - deps * ARCSEC))), mul(rotZ(-z), mul(rotY(theta), rotZ(-zeta))))
        let kappa = 20.49552 * ARCSEC, e = 0.016708634 - 0.000042037 * t, pi = (102.93735 + 1.71946 * t) * DEG
        let lon = (sun[5] + (20.4898 / sun[4] - dpsi) / 3600) * DEG
        let vx = kappa * (sin(lon) - e * sin(pi)), vy = -kappa * (cos(lon) - e * cos(pi))
        let v = [vx, vy * cos(eps), vy * sin(eps)]
        return stars.map { s in
            let ra = s[0], dec = s[1], mag = s[2], pmRa = s[3], pmDec = s[4]
            let d = (dec + pmDec * years / 3600) * DEG, a = (ra + pmRa * years / 3600 / cos(dec * DEG)) * DEG
            let u0 = apply(m, [cos(d) * cos(a), cos(d) * sin(a), sin(d)])
            let u = [u0[0] + v[0], u0[1] + v[1], u0[2] + v[2]]
            let n = (u[0] * u[0] + u[1] * u[1] + u[2] * u[2]).squareRoot()
            return [((atan2(u[1], u[0]) / DEG).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360), asin(u[2] / n) / DEG, mag]
        }
    }

    // MARK: The sky

    static func axisPos(_ ax: [Double], _ x: Double) -> (Int, Double) {
        var i = 0
        while i < ax.count - 2 && x > ax[i + 1] { i += 1 }
        return (i, (x - ax[i]) / (ax[i + 1] - ax[i]))
    }

    /// Twilight sky luminance (cd/m^2): trilinear in log10, extrapolated outside the table.
    public static func twilightLuminance(_ altDeg: Double, _ dAzDeg: Double, _ sunAltDeg: Double) -> Double {
        let (i, fi) = axisPos(StarData.twAlt, altDeg), (j, fj) = axisPos(StarData.twDaz, dAzDeg), (k, fk) = axisPos(StarData.twSun, sunAltDeg)
        let nj = StarData.twDaz.count, nk = StarData.twSun.count
        var v = 0.0
        for (di, wi) in [(0, 1 - fi), (1, fi)] {
            for (dj, wj) in [(0, 1 - fj), (1, fj)] {
                for (dk, wk) in [(0, 1 - fk), (1, fk)] {
                    v += wi * wj * wk * StarData.twLogB[((i + di) * nj + (j + dj)) * nk + (k + dk)]
                }
            }
        }
        return pow(10, v)
    }

    /// Crumey (2014) threshold illuminance (lux) of a point source against luminance B (cd/m^2).
    static func brightLimit(_ B: Double) -> Double {
        let a1 = 6.112e-8, a2 = -1.598e-7, a3 = 1.167e-7, a4 = 4.988e-4, a5 = -3.014e-4
        let r = sqrt(max(0, a1 * sqrt(B) + a2 * pow(B, 0.75) + a3 * B))
        return pow(r + a4 * pow(B, 0.25) + a5 * sqrt(B), 2)
    }

    static func gasExtinction(_ elevationM: Double) -> Double {
        RAYLEIGH_K * pow(1 - 0.0065 * max(0, elevationM) / 288.15, 5.25588) + OZONE_K
    }

    static func airmass(_ altDeg: Double, _ elevationM: Double) -> Double {
        let s = cos(altDeg * DEG) / (1 + elevationM / EARTH_R_M)
        return 1 / sqrt(1 - s * s)
    }

    /// The aerosol optical depth that gives halakhic_calc's default extinction at a height.
    public static func defaultAod(_ elevationM: Double = 0) -> Double {
        let h = max(0, elevationM)
        return max(0, RAYLEIGH_K + 0.12 * exp(-h / 1500) - gasExtinction(h)) / AOD_TO_K
    }

    static func separation(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let c = sin(a.0 * DEG) * sin(b.0 * DEG) + cos(a.0 * DEG) * cos(b.0 * DEG) * cos((a.1 - b.1) * DEG)
        return acos(max(-1, min(1, c))) / DEG
    }

    static func threeTogether(_ pts: [(Double, Double)], _ d: Double) -> Bool {
        for i in pts.indices {
            var nb: [(Double, Double)] = []
            for j in pts.indices where j != i && separation(pts[i], pts[j]) <= d { nb.append(pts[j]) }
            for k in nb.indices { for l in (k + 1)..<max(k + 1, nb.count) where separation(nb[k], nb[l]) <= d { return true } }
        }
        return false
    }

    struct Params { let k, kSky, blp: Double; let together: Bool; let nearDeg, elevationM, marginMag: Double; let moon: MoonSource? }

    /// A star above 10 degrees with the faintest magnitude visible where it is (visible when mag <= limit).
    public struct SkyStar: Hashable, Sendable { public var alt, az, mag, limit: Double }

    static func skyAt(_ ms: Double, _ latDeg: Double, _ lonDeg: Double, _ stars: [[Double]], _ p: Params) -> [SkyStar] {
        let jd = jdOf(ms), t = lst(sunAt(jd), lonDeg)
        let (sunAlt, sunAz) = sunHorizontal(jd, latDeg, lonDeg)
        var moon: (pos: (Double, Double), Istar: Double, I: Double)? = nil
        if let m = p.moon?(ms) {
            let (mAlt, mAz) = altAz(m.raDeg, m.decDeg, t, latDeg)
            if mAlt > 0 {
                let a = m.phaseAngleDeg
                let mag = 0.026 * a + 4e-9 * pow(a, 4) - 12.73
                let Istar = pow(10, -0.4 * (mag + 13.99))
                let I = Istar * pow(10, -0.4 * p.k * airmass(mAlt, p.elevationM))
                moon = ((mAlt, mAz), Istar, I)
            }
        }
        var out: [SkyStar] = []
        for s in stars {
            let (trueAlt, az) = altAz(s[0], s[1], t, latDeg)
            let alt = trueAlt + 1 / tan((trueAlt + 7.31 / (trueAlt + 4.4)) * DEG) / 60
            if alt <= MIN_ALT_DEG { continue }
            var dAz = abs(az - sunAz)
            if dAz > 180 { dAz = 360 - dAz }
            let X = airmass(alt, p.elevationM)
            var B = twilightLuminance(alt, dAz, sunAlt) * (1 - pow(10, -0.4 * p.kSky * X)) + p.blp + NATURAL_SKY_CDM2
            if let moon = moon {
                let d = max(separation(moon.pos, (alt, az)), 0.25)
                let ext = pow(10, -0.4 * p.k * X)
                B += 3.183e-6 * 4.63e7 * moon.I / 10.76 / (d * d)
                if d <= 5 { B += 3.183e-6 * 6.25e7 * moon.Istar / 10.76 * (ext - ext * ext) / (d * d) }
                let cosd = cos(d * DEG)
                let f = pow(10, 5.36) * (1.06 + cosd * cosd) + pow(10, 6.15 - d / 40) + 6.2e7 / (d * d)
                B += 3.183e-6 * f * (1 - ext) * moon.I / 10.76
            }
            let I = brightLimit(B) * pow(10, 0.4 * p.k * X)
            out.append(SkyStar(alt: alt, az: az, mag: s[2], limit: -2.5 * log10(I) - 13.99 - p.marginMag))
        }
        return out
    }

    static func starsVisible(_ ms: Double, _ latDeg: Double, _ lonDeg: Double, _ stars: [[Double]], _ p: Params) -> Bool {
        let seen = skyAt(ms, latDeg, lonDeg, stars, p).filter { $0.mag <= $0.limit }.map { ($0.alt, $0.az) }
        return p.together ? threeTogether(seen, p.nearDeg) : seen.count >= 3
    }

    static func paramsOf(_ o: Options) -> Params {
        let cls = o.stars ?? .medium
        let gas = gasExtinction(o.elevationM ?? 0)
        return Params(k: gas + AOD_TO_K * max(0, o.aod),
                      kSky: gas + AOD_TO_K * max(0, (o.skyAod?.isFinite ?? false) ? o.skyAod! : o.aod),
                      blp: max(0, o.blpCdM2 ?? 0), together: o.together ?? (cls == .small), nearDeg: o.nearDeg ?? 10,
                      elevationM: max(0, o.elevationM ?? 0), marginMag: (o.marginMag?.isFinite ?? false) ? o.marginMag! : 1.0, moon: o.moon)
    }

    /// The stars of a class above 10 degrees at an instant, each with its limiting magnitude.
    public static func starsAt(_ ms: Double, _ latDeg: Double, _ lonDeg: Double, _ options: Options) -> [SkyStar] {
        skyAt(ms, latDeg, lonDeg, starsFor(options.stars ?? .medium, ms), paramsOf(options))
    }

    /// The Sun's topocentric altitude and azimuth (deg) at an instant, unrefracted.
    public static func sunAltAz(_ ms: Double, _ latDeg: Double, _ lonDeg: Double) -> (Double, Double) {
        sunHorizontal(jdOf(ms), latDeg, lonDeg)
    }

    static func utcNoonMs(_ date: PlainDate, _ lonDeg: Double) -> Double {
        Double(date.epochDay) * 86400000 + 12 * 3600000 - lonDeg / 15 * 3600000
    }

    /// Instant (epoch ms) the Sun's centre reaches altitude hDeg in the evening of a date, or NaN.
    public static func eveningSunAt(_ date: PlainDate, _ latDeg: Double, _ lonDeg: Double, _ hDeg: Double) -> Double {
        let noon = utcNoonMs(date, lonDeg)
        let alt: (Double) -> Double = { ms in sunHorizontal(jdOf(ms), latDeg, lonDeg).0 }
        var lo = noon, hi = noon + 12 * 3600000
        if alt(lo) < hDeg || alt(hi) > hDeg { return .nan }
        for _ in 0..<40 { let m = (lo + hi) / 2; if alt(m) > hDeg { lo = m } else { hi = m } }
        return (lo + hi) / 2
    }

    /// Instant (epoch ms) the Sun's centre reaches altitude hDeg in the morning of a date, or NaN.
    public static func morningSunAt(_ date: PlainDate, _ latDeg: Double, _ lonDeg: Double, _ hDeg: Double) -> Double {
        let noon = utcNoonMs(date, lonDeg)
        let alt: (Double) -> Double = { ms in sunHorizontal(jdOf(ms), latDeg, lonDeg).0 }
        var lo = noon - 12 * 3600000, hi = noon
        if alt(lo) > hDeg || alt(hi) < hDeg { return .nan }
        for _ in 0..<40 { let m = (lo + hi) / 2; if alt(m) < hDeg { lo = m } else { hi = m } }
        return (lo + hi) / 2
    }

    private static var starCache = BoundedCache<String, [[Double]]>(limit: 16)
    private static let catalogue: [[Double]] = (0..<StarData.starCount).map { Array(StarData.stars[(5 * $0)..<(5 * $0 + 5)]) }

    static func starsFor(_ cls: StarClass, _ ms: Double) -> [[Double]] {
        let day = floor(ms / 86400000)
        lock.lock(); defer { lock.unlock() }
        return starCache.get("\(cls.rawValue)\(day)") {
            let (lo, hi) = cls == .small ? (3.0, 4.0) : (2.0, 3.0)
            return apparentStars(catalogue.filter { $0[2] >= lo && $0[2] <= hi }, jdOf((day + 0.5) * 86400000))
        }
    }

    /// Nightfall by the stars on the evening of a date: ms, and whether three stars were seen before the Sun was 18
    /// degrees down (else that moment, reached false). NaN if the Sun doesn't set.
    public static func starNightfall(_ date: PlainDate, _ latDeg: Double, _ lonDeg: Double, _ options: Options) -> (ms: Double, reached: Bool) {
        let cls = options.stars ?? .medium
        let p = paramsOf(options)
        let start = eveningSunAt(date, latDeg, lonDeg, -0.833)
        let end = eveningSunAt(date, latDeg, lonDeg, -18)
        if !start.isFinite { return (.nan, false) }
        let stars = starsFor(cls, start)
        let stop = end.isFinite ? end : start + 4 * 3600000
        let step = 120000.0
        var prev = start, t = start
        while t <= stop {
            if starsVisible(t, latDeg, lonDeg, stars, p) {
                var lo = prev, hi = t
                while hi - lo > 5000 { let m = (lo + hi) / 2; if starsVisible(m, latDeg, lonDeg, stars, p) { hi = m } else { lo = m } }
                return (hi, true)
            }
            prev = t
            t += step
        }
        return (stop, false)
    }

    /// Nightfall at the day's haze minus nightfall at a reference haze (ms; positive = later), the twilight sky held at
    /// the reference haze.
    public static func hazeDelay(_ date: PlainDate, _ latDeg: Double, _ lonDeg: Double, aod: Double, aodRef: Double,
                                 options: Options? = nil) -> HazeDelay {
        if !(aod.isFinite && aodRef.isFinite) || aod == aodRef { return HazeDelay(ms: 0, status: .none) }
        var oa = options ?? Options(aod: aod)
        oa.aod = aod; oa.skyAod = aodRef
        var ob = options ?? Options(aod: aodRef)
        ob.aod = aodRef; ob.skyAod = aodRef
        let a = starNightfall(date, latDeg, lonDeg, oa)
        let b = starNightfall(date, latDeg, lonDeg, ob)
        let d = a.ms - b.ms
        if !d.isFinite { return HazeDelay(ms: 0, status: .none) }
        if a.reached && b.reached { return HazeDelay(ms: d, status: .modeled) }
        if b.reached { return HazeDelay(ms: d, status: .atLeast) }
        if a.reached { return HazeDelay(ms: d, status: .atMost) }
        return HazeDelay(ms: .nan, status: .unresolved)
    }

    /// hazeDelay's milliseconds alone (the bound where there is only a bound, 0 where there is neither).
    public static func hazeDelayMs(_ date: PlainDate, _ latDeg: Double, _ lonDeg: Double, aod: Double, aodRef: Double, options: Options? = nil) -> Double {
        let ms = hazeDelay(date, latDeg, lonDeg, aod: aod, aodRef: aodRef, options: options).ms
        return ms.isFinite ? ms : 0
    }

    // MARK: Haze data for a place

    /// A series' value at an instant (linear between hours), NaN outside it or at a gap.
    public static func hazeSeriesAt(_ s: HazeSeries, _ ms: Double) -> Double {
        let x = (ms / 1000 - s.t0) / s.step
        if !(x >= 0 && x <= Double(s.aod.count - 1)) { return .nan }
        let i = min(Int(floor(x)), s.aod.count - 2), f = x - Double(i)
        let a = s.aod[i], b = s.aod[i + 1]
        guard let av = a, let bv = b else { return f < 0.5 ? (a ?? .nan) : (b ?? .nan) }
        return av + (bv - av) * f
    }

    private static var altCache: [HazeSeries: [Double]] = [:]
    private static var normalsCache: [String: (monthly: [Double], reference: Double)?] = [:]

    static func normalsAt(_ s: HazeSeries, _ m: HazeMoment) -> (monthly: [Double], reference: Double)? {
        lock.lock(); defer { lock.unlock() }
        let key = "\(s.hashValue)|\(s.t0)|\(s.aod.count)|\(m.depressionDeg)|\(m.rising ? "r" : "s")"
        if let v = normalsCache[key] { return v }
        let n = s.aod.count
        let alt: [Double]
        if let a = altCache[s] { alt = a } else {
            alt = (0..<n).map { i in sunHorizontal(jdOf((s.t0 + Double(i) * s.step) * 1000), s.lat, s.lon).0 }
            if altCache.count > 8 { altCache.removeAll() }
            altCache[s] = alt
        }
        let h = -m.depressionDeg
        var sum = [Double](repeating: 0, count: 12), cnt = [Int](repeating: 0, count: 12)
        let noonOffset = -s.lon / 15 * 3600
        var day = floor(s.t0 / 86400) * 86400
        while day <= s.t0 + Double(n - 1) * s.step {
            let noon = day + 43200 + noonOffset
            let from = m.rising ? noon - 43200 : noon, to = from + 43200
            let i0 = max(0, Int(ceil((from - s.t0) / s.step))), i1 = min(n - 1, Int(floor((to - s.t0) / s.step)))
            var i = i0
            while i < i1 {
                let a = alt[i], b = alt[i + 1]
                if m.rising ? (a < h && b >= h) : (a > h && b <= h) {
                    let f = (h - a) / (b - a), va = s.aod[i], vb = s.aod[i + 1]
                    let v: Double? = (va == nil || vb == nil) ? (f < 0.5 ? va : vb) : va! + (vb! - va!) * f
                    if AtmosphereGuard.plausibleAod(v) != nil {
                        let mo = PlainDate(epochDay: Int(floor(day / 86400))).month - 1
                        sum[mo] += v!; cnt[mo] += 1
                    }
                    break
                }
                i += 1
            }
            day += 86400
        }
        let have = cnt.filter { $0 >= 10 }.count
        var res: (monthly: [Double], reference: Double)? = nil
        if have >= 9 {
            let raw = (0..<12).map { cnt[$0] >= 10 ? sum[$0] / Double(cnt[$0]) : .nan }
            let mean = raw.filter { $0.isFinite }.reduce(0, +) / Double(have)
            let monthly = raw.map { $0.isFinite ? $0 : mean }
            res = (monthly, monthly.reduce(0, +) / 12)
        }
        if normalsCache.count > 64 { normalsCache.removeAll() }
        normalsCache[key] = res
        return res
    }

    /// The aerosol optical depth at a date's moment (the forecast's, else the month's average) and the place's average
    /// to compare it with; nil where the Sun doesn't get that low for most of the year.
    public static func hazeOn(_ haze: HazeData, _ date: PlainDate, _ moment: HazeMoment) -> (aod: Double, aodRef: Double, forecast: Bool)? {
        let s = haze.normals
        if s.aod.isEmpty { return nil }
        guard let nm = normalsAt(s, moment) else { return nil }
        var scale = 1.0
        if let sc = haze.aodScale {
            if sc.isFinite && sc >= 0.1 && sc <= 10 { scale = sc }
            else { AtmosphereGuard.report("haze calibration factor \(AtmosphereGuard.fmt(sc))") }
        }
        let aodRef = nm.reference * scale
        if aodRef.isFinite && aodRef > AtmosphereGuard.Limits.aod.1 { AtmosphereGuard.report("haze average \(aodRef)"); return nil }
        let t = moment.rising ? morningSunAt(date, s.lat, s.lon, -moment.depressionDeg) : eveningSunAt(date, s.lat, s.lon, -moment.depressionDeg)
        let f = haze.forecast != nil && t.isFinite ? hazeSeriesAt(haze.forecast!, t) : .nan
        if f.isFinite && f >= 0 && AtmosphereGuard.plausibleAod(f) == nil { AtmosphereGuard.report("haze forecast \(f)") }
        if AtmosphereGuard.plausibleAod(f) != nil { return (haze.forecastSource == "gefs" ? f : f * scale, aodRef, true) }
        let doy = Double(date.epochDay - PlainDate(year: date.year, month: 1, day: 1).epochDay + 1)
        let mo = nm.monthly, d = doy < MID_MONTH_DOY[0] ? doy + 365 : doy
        var aod = mo[0]
        for i in 0..<12 {
            let a = MID_MONTH_DOY[i], b = i < 11 ? MID_MONTH_DOY[i + 1] : MID_MONTH_DOY[0] + 365
            if d >= a && d <= b { aod = mo[i] + (mo[(i + 1) % 12] - mo[i]) * (d - a) / (b - a); break }
        }
        return (aod * scale, aodRef, false)
    }

    /// ROYZmanim.hazeDelayEntry without the calendar: the delay for Tzet at `degree` below the horizon, capped at
    /// maxDelayMinutes either way (default 15; nil = no cap), a bound standing in where the model has only a bound.
    public static func hazeDelayEntry(_ haze: HazeData, _ date: PlainDate, latitude: Double, longitude: Double, elevationM: Double,
                                      degree: Double, maxDelayMinutes: Double? = 15, starOptions: Options? = nil) -> HazeDelay {
        var d: HazeDelay
        if let h = hazeOn(haze, date, HazeMoment(depressionDeg: degree, rising: false)) {
            var o = starOptions ?? Options(aod: h.aod)
            o.blpCdM2 = haze.blpCdM2
            o.elevationM = elevationM
            d = hazeDelay(date, latitude, longitude, aod: h.aod, aodRef: h.aodRef, options: o)
        } else {
            d = HazeDelay(ms: 0, status: .none)
        }
        let cap = maxDelayMinutes.map { $0 * 60000 } ?? .infinity
        var ms = d.ms
        if d.status == .unresolved { ms = 0 }
        else if d.status == .atLeast { ms = max(ms, cap == .infinity ? ms : cap) }
        else if d.status == .atMost { ms = min(ms, cap == .infinity ? ms : -cap) }
        ms = max(-cap, min(cap, ms))
        return HazeDelay(ms: ms, status: d.status)
    }
}
