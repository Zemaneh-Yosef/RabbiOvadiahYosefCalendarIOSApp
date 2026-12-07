// SkyMoon.swift — the Moon for the drawn sky: where it is (apparent, as seen from the place), its phase and distance. The
// Android app (classes/netz/SkyMoon.kt, commit efee2b7) and the website ask Astronomy Engine (D. Cosine, v2.1.19) for these;
// this is that library's own algorithm, ported for just this: the Moon's geocentric place (its CalcMoon: the Improved Lunar
// Ephemeris after Montenbruck & Pfleger), the observer's place (IAU 2000B nutation, IAU 2006 precession, its sidereal time
// and Earth ellipsoid), the equator of date, the horizon with its "normal" refraction, and the phase angle against the
// Sun (its truncated VSOP87 for the Earth). Time is UTC taken as UT1, with its Espenak-Meeus Delta T, as it does.

import Foundation

public enum SkyMoon {
    /// The Moon at an instant (epoch ms) from a place (deg; heightM above sea level, below it taken as 0), as
    /// Astronomy Engine has it: equator(Moon, of date, aberration corrected) -> horizon(normal refraction), illumination's
    /// phase angle, the topocentric distance.
    public static func at(epochMs: Double, lat: Double, lon: Double, heightM: Double) -> PhysicalSky.Moon {
        let t = AETime(ut: (epochMs - 946_728_000_000) / 86_400_000)
        let observer = (lat: lat, lon: lon, heightM: max(0, heightM))
        let gc = geoMoon(t)
        // the observer's place, J2000
        let obs = precession(nutation(terra(observer, t.siderealHours), t, into2000: true), t, into2000: true)
        let j2000 = gc - obs
        // to the equator of date
        let date = nutation(precession(j2000, t, into2000: false), t, into2000: false)
        let eq = vectorToRaDec(date)
        let hor = horizon(t, observer, raHours: eq.raHours, decDeg: eq.decDeg)
        // the phase: the angle at the Moon between the Earth and the Sun
        let hc = calcEarth(t) + gc
        return PhysicalSky.Moon(altDeg: hor.alt, azDeg: hor.az, phaseAngleDeg: angleBetween(gc, hc), distanceKm: eq.dist * kmPerAU)
    }

    /// The Moon at a moment.
    public static func at(_ date: Date, lat: Double, lon: Double, heightM: Double) -> PhysicalSky.Moon {
        at(epochMs: date.timeIntervalSince1970 * 1000, lat: lat, lon: lon, heightM: heightM)
    }

    // MARK: - Time

    static let kmPerAU = 1.4959787069098932e+8
    private static let asec2rad = 4.848136811095359935899141e-6
    private static let asec360 = 1_296_000.0
    /// arcseconds per radian
    private static let arc = 3600.0 * 180.0 / Double.pi
    private static let pi2 = 2 * Double.pi
    private static let earthFlattening = 0.996647180302104
    private static let earthEquatorialRadiusKm = 6378.1366
    private static let earthEquatorialRadiusAU = earthEquatorialRadiusKm / kmPerAU
    private static let rad2hour = 3.819718634205488
    private static let hour2rad = 0.2617993877991494365
    private static let daysPerTropicalYear = 365.24217

    /// A moment as Astronomy Engine keeps it: days since 2000-01-01 12:00 UT, and in Terrestrial Time; with its nutation
    /// and sidereal time worked out once.
    struct AETime {
        let ut: Double, tt: Double
        /// nutation in longitude and obliquity (arcsec), mean and true obliquity (deg), the equation of the equinoxes (s)
        let dpsi: Double, deps: Double, mobl: Double, tobl: Double, ee: Double

        init(ut: Double) {
            self.ut = ut
            tt = ut + SkyMoon.deltaT(ut) / 86400
            // its iau2000b: the five largest terms of the IAU 2000B nutation
            let t = tt / 36525
            let elp = fmod(1287104.79305 + t * 129596581.0481, SkyMoon.asec360) * SkyMoon.asec2rad
            let f = fmod(335779.526232 + t * 1739527262.8478, SkyMoon.asec360) * SkyMoon.asec2rad
            let d = fmod(1072260.70369 + t * 1602961601.2090, SkyMoon.asec360) * SkyMoon.asec2rad
            let om = fmod(450160.398036 - t * 6962890.5431, SkyMoon.asec360) * SkyMoon.asec2rad
            var sarg = sin(om), carg = cos(om)
            var dp = (-172064161.0 - 174666.0 * t) * sarg + 33386.0 * carg
            var de = (92052331.0 + 9086.0 * t) * carg + 15377.0 * sarg
            var arg = 2.0 * (f - d + om)
            sarg = sin(arg); carg = cos(arg)
            dp += (-13170906.0 - 1675.0 * t) * sarg - 13696.0 * carg
            de += (5730336.0 - 3015.0 * t) * carg - 4587.0 * sarg
            arg = 2.0 * (f + om)
            sarg = sin(arg); carg = cos(arg)
            dp += (-2276413.0 - 234.0 * t) * sarg + 2796.0 * carg
            de += (978459.0 - 485.0 * t) * carg + 1374.0 * sarg
            arg = 2.0 * om
            sarg = sin(arg); carg = cos(arg)
            dp += (2074554.0 + 207.0 * t) * sarg - 698.0 * carg
            de += (-897492.0 + 470.0 * t) * carg - 291.0 * sarg
            sarg = sin(elp); carg = cos(elp)
            dp += (1475877.0 - 3633.0 * t) * sarg + 11817.0 * carg
            de += (73871.0 - 184.0 * t) * carg - 1924.0 * sarg
            dpsi = -0.000135 + dp * 1.0e-7
            deps = +0.000388 + de * 1.0e-7
            mobl = SkyMoon.meanObliquity(tt)
            tobl = mobl + deps / 3600.0
            ee = dpsi * cos(mobl * DEG) / 15.0
        }

        /// Greenwich apparent sidereal time (sidereal hours, 0..<24).
        var siderealHours: Double {
            let t = tt / 36525.0
            let eqeq = 15.0 * ee
            // the Earth rotation angle
            let thet1 = 0.7790572732640 + 0.00273781191135448 * ut
            let thet3 = fmod(ut, 1.0)
            var theta = 360.0 * fmod(thet1 + thet3, 1.0)
            if theta < 0 { theta += 360 }
            var st = -0.0000000368 * t - 0.000029956
            st = st * t - 0.00000044
            st = st * t + 1.3915817
            st = st * t + 4612.156534
            st = eqeq + 0.014506 + st * t
            var gst = fmod(st / 3600.0 + theta, 360.0) / 15.0
            if gst < 0 { gst += 24 }
            return gst
        }
    }

    /// TT - UT (s): Espenak & Meeus's polynomials (Astronomy Engine's DeltaT_EspenakMeeus), ut in days since J2000.
    static func deltaT(_ ut: Double) -> Double {
        let y = 2000 + (ut - 14) / daysPerTropicalYear
        if y < -500 { let u = (y - 1820) / 100; return -20 + 32 * u * u }
        if y < 500 {
            let u = y / 100
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2, u5 = u2 * u3, u6 = u3 * u3
            return 10583.6 - 1014.41 * u + 33.78311 * u2 - 5.952053 * u3 - 0.1798452 * u4 + 0.022174192 * u5 + 0.0090316521 * u6
        }
        if y < 1600 {
            let u = (y - 1000) / 100
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2, u5 = u2 * u3, u6 = u3 * u3
            return 1574.2 - 556.01 * u + 71.23472 * u2 + 0.319781 * u3 - 0.8503463 * u4 - 0.005050998 * u5 + 0.0083572073 * u6
        }
        if y < 1700 {
            let u = y - 1600
            let u2 = u * u, u3 = u * u2
            return 120 - 0.9808 * u - 0.01532 * u2 + u3 / 7129.0
        }
        if y < 1800 {
            let u = y - 1700
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2
            return 8.83 + 0.1603 * u - 0.0059285 * u2 + 0.00013336 * u3 - u4 / 1174000
        }
        if y < 1860 {
            let u = y - 1800
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2, u5 = u2 * u3, u6 = u3 * u3, u7 = u3 * u4
            let a = 13.72 - 0.332447 * u + 0.0068612 * u2 + 0.0041116 * u3
            return a - 0.00037436 * u4 + 0.0000121272 * u5 - 0.0000001699 * u6 + 0.000000000875 * u7
        }
        if y < 1900 {
            let u = y - 1860
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2, u5 = u2 * u3
            return 7.62 + 0.5737 * u - 0.251754 * u2 + 0.01680668 * u3 - 0.0004473624 * u4 + u5 / 233174
        }
        if y < 1920 {
            let u = y - 1900
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2
            return -2.79 + 1.494119 * u - 0.0598939 * u2 + 0.0061966 * u3 - 0.000197 * u4
        }
        if y < 1941 {
            let u = y - 1920
            let u2 = u * u, u3 = u * u2
            return 21.20 + 0.84493 * u - 0.076100 * u2 + 0.0020936 * u3
        }
        if y < 1961 {
            let u = y - 1950
            let u2 = u * u, u3 = u * u2
            return 29.07 + 0.407 * u - u2 / 233 + u3 / 2547
        }
        if y < 1986 {
            let u = y - 1975
            let u2 = u * u, u3 = u * u2
            return 45.45 + 1.067 * u - u2 / 260 - u3 / 718
        }
        if y < 2005 {
            let u = y - 2000
            let u2 = u * u, u3 = u * u2, u4 = u2 * u2, u5 = u2 * u3
            return 63.86 + 0.3345 * u - 0.060374 * u2 + 0.0017275 * u3 + 0.000651814 * u4 + 0.00002373599 * u5
        }
        if y < 2050 { let u = y - 2000; return 62.92 + 0.32217 * u + 0.005589 * u * u }
        if y < 2150 { let u = (y - 1820) / 100; return -20 + 32 * u * u - 0.5628 * (2150 - y) }
        let u = (y - 1820) / 100
        return -20 + 32 * u * u
    }

    // MARK: - Frames

    /// The mean obliquity of the ecliptic (deg) at tt.
    static func meanObliquity(_ tt: Double) -> Double {
        let t = tt / 36525
        var asec = -0.0000000434 * t - 0.000000576
        asec = asec * t + 0.00200340
        asec = asec * t - 0.0001831
        asec = asec * t - 46.836769
        asec = asec * t + 84381.406
        return asec / 3600.0
    }

    /// A rotation as Astronomy Engine applies it: out[j] = sum over i of m[i][j] * v[i].
    private static func rotate(_ m: [[Double]], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(m[0][0] * v.x + m[1][0] * v.y + m[2][0] * v.z,
              m[0][1] * v.x + m[1][1] * v.y + m[2][1] * v.z,
              m[0][2] * v.x + m[1][2] * v.y + m[2][2] * v.z)
    }

    /// Precession (IAU 2006) between J2000 and the mean equator of date.
    static func precession(_ pos: SIMD3<Double>, _ time: AETime, into2000: Bool) -> SIMD3<Double> {
        var eps0 = 84381.406
        let t = time.tt / 36525
        var psia = -0.0000000951 * t + 0.000132851
        psia = psia * t - 0.00114045
        psia = psia * t - 1.0790069
        psia = psia * t + 5038.481507
        psia = psia * t
        var omegaa = 0.0000003337 * t - 0.000000467
        omegaa = omegaa * t - 0.00772503
        omegaa = omegaa * t + 0.0512623
        omegaa = omegaa * t - 0.025754
        omegaa = omegaa * t + eps0
        var chia = -0.0000000560 * t + 0.000170663
        chia = chia * t - 0.00121197
        chia = chia * t - 2.3814292
        chia = chia * t + 10.556403
        chia = chia * t
        eps0 *= asec2rad; psia *= asec2rad; omegaa *= asec2rad; chia *= asec2rad
        let sa = sin(eps0), ca = cos(eps0)
        let sb = sin(-psia), cb = cos(-psia)
        let sc = sin(-omegaa), cc = cos(-omegaa)
        let sd = sin(chia), cd = cos(chia)
        let xx = cd * cb - sb * sd * cc
        let yx = cd * sb * ca + sd * cc * cb * ca - sa * sd * sc
        let zx = cd * sb * sa + sd * cc * cb * sa + ca * sd * sc
        let xy = -sd * cb - sb * cd * cc
        let yy = -sd * sb * ca + cd * cc * cb * ca - sa * cd * sc
        let zy = -sd * sb * sa + cd * cc * cb * sa + ca * cd * sc
        let xz = sb * sc
        let yz = -sc * cb * ca - sa * cc
        let zz = -sc * cb * sa + cc * ca
        let m = into2000 ? [[xx, yx, zx], [xy, yy, zy], [xz, yz, zz]] : [[xx, xy, xz], [yx, yy, yz], [zx, zy, zz]]
        return rotate(m, pos)
    }

    /// Nutation between the mean and the true equator of date.
    static func nutation(_ pos: SIMD3<Double>, _ time: AETime, into2000: Bool) -> SIMD3<Double> {
        let oblm = time.mobl * DEG, oblt = time.tobl * DEG, psi = time.dpsi * asec2rad
        let cobm = cos(oblm), sobm = sin(oblm), cobt = cos(oblt), sobt = sin(oblt), cpsi = cos(psi), spsi = sin(psi)
        let xx = cpsi
        let yx = -spsi * cobm
        let zx = -spsi * sobm
        let xy = spsi * cobt
        let yy = cpsi * cobm * cobt + sobm * sobt
        let zy = cpsi * sobm * cobt - cobm * sobt
        let xz = spsi * sobt
        let yz = cpsi * cobm * sobt - sobm * cobt
        let zz = cpsi * sobm * sobt + cobm * cobt
        let m = into2000 ? [[xx, yx, zx], [xy, yy, zy], [xz, yz, zz]] : [[xx, xy, xz], [yx, yy, yz], [zx, zy, zz]]
        return rotate(m, pos)
    }

    /// The observer's place (AU) on the Earth's ellipsoid, on the true equator of date, at sidereal time st (hours).
    static func terra(_ o: (lat: Double, lon: Double, heightM: Double), _ st: Double) -> SIMD3<Double> {
        let phi = o.lat * DEG
        let sinphi = sin(phi), cosphi = cos(phi)
        let c = 1.0 / hypot(cosphi, sinphi * earthFlattening)
        let s = earthFlattening * earthFlattening * c
        let htKm = o.heightM / 1000.0
        let ach = earthEquatorialRadiusKm * c + htKm
        let ash = earthEquatorialRadiusKm * s + htKm
        let stlocl = (15.0 * st + o.lon) * DEG
        let sinst = sin(stlocl), cosst = cos(stlocl)
        return SIMD3(ach * cosphi * cosst / kmPerAU, ach * cosphi * sinst / kmPerAU, ash * sinphi / kmPerAU)
    }

    static func vectorToRaDec(_ pos: SIMD3<Double>) -> (raHours: Double, decDeg: Double, dist: Double) {
        let xyproj = pos.x * pos.x + pos.y * pos.y
        let dist = (xyproj + pos.z * pos.z).squareRoot()
        if xyproj == 0 { return (0, pos.z < 0 ? -90 : 90, dist) }
        var ra = rad2hour * atan2(pos.y, pos.x)
        if ra < 0 { ra += 24 }
        return (ra, atan2(pos.z, xyproj.squareRoot()) / DEG, dist)
    }

    private static func spin(_ angle: Double, _ p: SIMD3<Double>) -> SIMD3<Double> {
        let angr = angle * DEG
        let c = cos(angr), s = sin(angr)
        return SIMD3(c * p.x + s * p.y, -s * p.x + c * p.y, p.z)
    }

    /// Altitude and azimuth (deg) of RA / Dec of date, with Astronomy Engine's "normal" refraction (Saemundsson's, eased
    /// off below -1 degree).
    static func horizon(_ time: AETime, _ o: (lat: Double, lon: Double, heightM: Double), raHours: Double, decDeg: Double) -> (alt: Double, az: Double) {
        let latrad = o.lat * DEG, lonrad = o.lon * DEG, decrad = decDeg * DEG, rarad = raHours * hour2rad
        let sinlat = sin(latrad), coslat = cos(latrad), sinlon = sin(lonrad), coslon = cos(lonrad)
        let sindc = sin(decrad), cosdc = cos(decrad), sinra = sin(rarad), cosra = cos(rarad)
        let uze = SIMD3(coslat * coslon, coslat * sinlon, sinlat)
        let une = SIMD3(-sinlat * coslon, -sinlat * sinlon, coslat)
        let uwe = SIMD3(sinlon, -coslon, 0.0)
        let angle = -15.0 * time.siderealHours
        let uz = spin(angle, uze), un = spin(angle, une), uw = spin(angle, uwe)
        let p = SIMD3(cosdc * cosra, cosdc * sinra, sindc)
        let pz = p.x * uz.x + p.y * uz.y + p.z * uz.z
        let pn = p.x * un.x + p.y * un.y + p.z * un.z
        let pw = p.x * uw.x + p.y * uw.y + p.z * uw.z
        let proj = hypot(pn, pw)
        var az = 0.0
        if proj > 0 {
            az = -atan2(pw, pn) / DEG
            if az < 0 { az += 360 }
        }
        var zd = atan2(proj, pz) / DEG
        zd -= refraction(90.0 - zd)
        return (90.0 - zd, az)
    }

    /// Astronomy Engine's RefractionAngle(Normal, altitude) (deg).
    static func refraction(_ altitude: Double) -> Double {
        if altitude < -90 || altitude > 90 { return 0 }
        let hd = max(altitude, -1.0)
        var refr = (1.02 / tan((hd + 10.3 / (hd + 5.11)) * DEG)) / 60.0
        if altitude < -1.0 { refr *= (altitude + 90.0) / 89.0 }
        return refr
    }

    static func angleBetween(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let r = (a * a).sum().squareRoot() * (b * b).sum().squareRoot()
        if r < 1.0e-8 { return 0 }
        let dot = (a.x * b.x + a.y * b.y + a.z * b.z) / r
        if dot <= -1 { return 180 }
        if dot >= 1 { return 0 }
        return acos(dot) / DEG
    }

    // MARK: - The Moon and the Earth

    /// The Moon's geocentric place, J2000 equator (AU): its CalcMoon's ecliptic of date, to the equator, then precessed.
    static func geoMoon(_ time: AETime) -> SIMD3<Double> {
        let m = calcMoon(time)
        let distCosLat = m.dist * cos(m.lat)
        let ecl = SIMD3(distCosLat * cos(m.lon), distCosLat * sin(m.lon), m.dist * sin(m.lat))
        let obl = meanObliquity(time.tt) * DEG
        let cosObl = cos(obl), sinObl = sin(obl)
        let eq = SIMD3(ecl.x, ecl.y * cosObl - ecl.z * sinObl, ecl.y * sinObl + ecl.z * cosObl)
        return precession(eq, time, into2000: true)
    }

    /// A complex number multiplied as Python's are (the series below are written with them).
    private struct C {
        var re: Double, im: Double
        static func * (a: C, b: C) -> C { C(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re) }
    }

    /// The Moon's geocentric ecliptic longitude and latitude (rad, of date) and distance (AU).
    static func calcMoon(_ time: AETime) -> (lon: Double, lat: Double, dist: Double) {
        let T = time.tt / 36525
        func sine(_ phi: Double) -> Double { sin(pi2 * phi) }
        func frac(_ x: Double) -> Double { x - floor(x) }
        let T2 = T * T
        var dlam = 0.0, ds = 0.0, gam1c = 0.0, sinpi = 3422.7000
        let s1 = sine(0.19833 + 0.05611 * T)
        let s2 = sine(0.27869 + 0.04508 * T)
        let s3 = sine(0.16827 - 0.36903 * T)
        let s4 = sine(0.34734 - 5.37261 * T)
        let s5 = sine(0.10498 - 5.37899 * T)
        let s6 = sine(0.42681 - 0.41855 * T)
        let s7 = sine(0.14943 - 5.37511 * T)
        let dl0 = 0.84 * s1 + 0.31 * s2 + 14.27 * s3 + 7.26 * s4 + 0.28 * s5 + 0.24 * s6
        let dl = 2.94 * s1 + 0.31 * s2 + 14.27 * s3 + 9.34 * s4 + 1.12 * s5 + 0.83 * s6
        let dls = -6.40 * s1 - 1.89 * s6
        let df = 0.21 * s1 + 0.31 * s2 + 14.27 * s3 - 88.70 * s4 - 15.30 * s5 + 0.24 * s6 - 1.86 * s7
        let dd = dl0 - dls
        let dgam = -3332E-9 * sine(0.59734 - 5.37261 * T) - 539E-9 * sine(0.35498 - 5.37899 * T) - 64E-9 * sine(0.39943 - 5.37511 * T)
        let l0 = pi2 * frac(0.60643382 + 1336.85522467 * T - 0.00000313 * T2) + dl0 / arc
        let l = pi2 * frac(0.37489701 + 1325.55240982 * T + 0.00002565 * T2) + dl / arc
        let ls = pi2 * frac(0.99312619 + 99.99735956 * T - 0.00000044 * T2) + dls / arc
        let f = pi2 * frac(0.25909118 + 1342.22782980 * T - 0.00000892 * T2) + df / arc
        let d = pi2 * frac(0.82736186 + 1236.85308708 * T - 0.00000397 * T2) + dd / arc

        // ex[j][i] for j in -6...6, i in 1...4
        var ex = [C](repeating: C(re: 0, im: 0), count: 13 * 4)
        func idx(_ j: Int, _ i: Int) -> Int { (j + 6) * 4 + (i - 1) }
        for i in 1...4 {
            let arg: Double, mx: Int, fac: Double
            switch i {
            case 1: arg = l; mx = 4; fac = 1.000002208
            case 2: arg = ls; mx = 3; fac = 0.997504612 - 0.002495388 * T
            case 3: arg = f; mx = 4; fac = 1.000002708 + 139.978 * dgam
            default: arg = d; mx = 6; fac = 1.0
            }
            ex[idx(0, i)] = C(re: 1, im: 0)
            ex[idx(1, i)] = C(re: fac * cos(arg), im: fac * sin(arg))
            if mx >= 2 { for j in 2...mx { ex[idx(j, i)] = ex[idx(j - 1, i)] * ex[idx(1, i)] } }
            for j in 1...mx { let e = ex[idx(j, i)]; ex[idx(-j, i)] = C(re: e.re, im: -e.im) }
        }

        for (cl, cs, cg, cp, p, q, r, s) in addSol {
            // the product of the non-zero factors, in order (as the generated code multiplies them)
            var z: C? = nil
            for (k, i) in [(p, 1), (q, 2), (r, 3), (s, 4)] where k != 0 {
                let e = ex[idx(k, i)]
                z = z.map { $0 * e } ?? e
            }
            let zz = z ?? C(re: 1, im: 0)
            dlam += cl * zz.im
            ds += cs * zz.im
            gam1c += cg * zz.re
            sinpi += cp * zz.re
        }

        func addn(_ coeffn: Double, _ p: Int, _ q: Int, _ r: Int, _ s: Int) -> Double {
            coeffn * (ex[idx(p, 1)] * ex[idx(q, 2)] * ex[idx(r, 3)] * ex[idx(s, 4)]).im
        }
        var n = addn(-526.069, 0, 0, 1, -2)
        n += addn(-3.352, 0, 0, 1, -4)
        n += addn(+44.297, +1, 0, 1, -2)
        n += addn(-6.000, +1, 0, 1, -4)
        n += addn(+20.599, -1, 0, 1, 0)
        n += addn(-30.598, -1, 0, 1, -2)
        n += addn(-24.649, -2, 0, 1, 0)
        n += addn(-2.000, -2, 0, 1, -2)
        n += addn(-22.571, 0, +1, 1, -2)
        n += addn(+10.985, 0, -1, 1, -2)

        // summed first, left to right, as the original adds them
        var extra = 0.82 * sine(0.7736 - 62.5512 * T)
        extra += 0.31 * sine(0.0466 - 125.1025 * T)
        extra += 0.35 * sine(0.5785 - 25.1042 * T)
        extra += 0.66 * sine(0.4591 + 1335.8075 * T)
        extra += 0.64 * sine(0.3130 - 91.5680 * T)
        extra += 1.14 * sine(0.1480 + 1331.2898 * T)
        extra += 0.21 * sine(0.5918 + 1056.5859 * T)
        extra += 0.44 * sine(0.5784 + 1322.8595 * T)
        extra += 0.24 * sine(0.2275 - 5.7374 * T)
        extra += 0.28 * sine(0.2965 + 2.6929 * T)
        extra += 0.33 * sine(0.3132 + 6.3368 * T)
        dlam += extra

        let S = f + ds / arc
        let latSeconds = (1.000002708 + 139.978 * dgam) * (18518.511 + 1.189 + gam1c) * sin(S) - 6.24 * sin(3 * S) + n
        return (pi2 * frac((l0 + dlam / arc) / pi2),
                (Double.pi / (180 * 3600)) * latSeconds,
                (arc * earthEquatorialRadiusAU) / (0.999953253 * sinpi))
    }

    /// The Earth's heliocentric place, J2000 equator (AU): its truncated VSOP87.
    static func calcEarth(_ time: AETime) -> SIMD3<Double> {
        let t = time.tt / 365_250.0
        func formula(_ series: [[(Double, Double, Double)]], clampAngle: Bool) -> Double {
            var tpower = 1.0, coord = 0.0
            for terms in series {
                var sum = 0.0
                for (ampl, phas, freq) in terms { sum += ampl * cos(phas + freq * t) }
                var incr = tpower * sum
                if clampAngle { incr = fmod(incr, pi2) }
                coord += incr
                tpower *= t
            }
            return coord
        }
        let lon = formula(earthLon, clampAngle: true), lat = formula(earthLat, clampAngle: false), rad = formula(earthRad, clampAngle: false)
        let rCosLat = rad * cos(lat)
        let e = SIMD3(rCosLat * cos(lon), rCosLat * sin(lon), rad * sin(lat))
        return SIMD3(e.x + 0.000000440360 * e.y - 0.000000190919 * e.z,
                     -0.000000479966 * e.x + 0.917482137087 * e.y - 0.397776982902 * e.z,
                     0.397776982902 * e.y + 0.917482137087 * e.z)
    }

    // MARK: - Astronomy Engine's tables

    /// AddSol(coeffl, coeffs, coeffg, coeffp, p, q, r, s)
    private static let addSol: [(Double, Double, Double, Double, Int, Int, Int, Int)] = [
        (13.902, 14.06, -0.001, 0.2607, 0, 0, 0, 4),
        (0.403, -4.01, 0.394, 0.0023, 0, 0, 0, 3),
        (2369.912, 2373.36, 0.601, 28.2333, 0, 0, 0, 2),
        (-125.154, -112.79, -0.725, -0.9781, 0, 0, 0, 1),
        (1.979, 6.98, -0.445, 0.0433, 1, 0, 0, 4),
        (191.953, 192.72, 0.029, 3.0861, 1, 0, 0, 2),
        (-8.466, -13.51, 0.455, -0.1093, 1, 0, 0, 1),
        (22639.5, 22609.07, 0.079, 186.5398, 1, 0, 0, 0),
        (18.609, 3.59, -0.094, 0.0118, 1, 0, 0, -1),
        (-4586.465, -4578.13, -0.077, 34.3117, 1, 0, 0, -2),
        (3.215, 5.44, 0.192, -0.0386, 1, 0, 0, -3),
        (-38.428, -38.64, 0.001, 0.6008, 1, 0, 0, -4),
        (-0.393, -1.43, -0.092, 0.0086, 1, 0, 0, -6),
        (-0.289, -1.59, 0.123, -0.0053, 0, 1, 0, 4),
        (-24.42, -25.1, 0.04, -0.3, 0, 1, 0, 2),
        (18.023, 17.93, 0.007, 0.1494, 0, 1, 0, 1),
        (-668.146, -126.98, -1.302, -0.3997, 0, 1, 0, 0),
        (0.56, 0.32, -0.001, -0.0037, 0, 1, 0, -1),
        (-165.145, -165.06, 0.054, 1.9178, 0, 1, 0, -2),
        (-1.877, -6.46, -0.416, 0.0339, 0, 1, 0, -4),
        (0.213, 1.02, -0.074, 0.0054, 2, 0, 0, 4),
        (14.387, 14.78, -0.017, 0.2833, 2, 0, 0, 2),
        (-0.586, -1.2, 0.054, -0.01, 2, 0, 0, 1),
        (769.016, 767.96, 0.107, 10.1657, 2, 0, 0, 0),
        (1.75, 2.01, -0.018, 0.0155, 2, 0, 0, -1),
        (-211.656, -152.53, 5.679, -0.3039, 2, 0, 0, -2),
        (1.225, 0.91, -0.03, -0.0088, 2, 0, 0, -3),
        (-30.773, -34.07, -0.308, 0.3722, 2, 0, 0, -4),
        (-0.57, -1.4, -0.074, 0.0109, 2, 0, 0, -6),
        (-2.921, -11.75, 0.787, -0.0484, 1, 1, 0, 2),
        (1.267, 1.52, -0.022, 0.0164, 1, 1, 0, 1),
        (-109.673, -115.18, 0.461, -0.949, 1, 1, 0, 0),
        (-205.962, -182.36, 2.056, 1.4437, 1, 1, 0, -2),
        (0.233, 0.36, 0.012, -0.0025, 1, 1, 0, -3),
        (-4.391, -9.66, -0.471, 0.0673, 1, 1, 0, -4),
        (0.283, 1.53, -0.111, 0.006, 1, -1, 0, 4),
        (14.577, 31.7, -1.54, 0.2302, 1, -1, 0, 2),
        (147.687, 138.76, 0.679, 1.1528, 1, -1, 0, 0),
        (-1.089, 0.55, 0.021, 0.0, 1, -1, 0, -1),
        (28.475, 23.59, -0.443, -0.2257, 1, -1, 0, -2),
        (-0.276, -0.38, -0.006, -0.0036, 1, -1, 0, -3),
        (0.636, 2.27, 0.146, -0.0102, 1, -1, 0, -4),
        (-0.189, -1.68, 0.131, -0.0028, 0, 2, 0, 2),
        (-7.486, -0.66, -0.037, -0.0086, 0, 2, 0, 0),
        (-8.096, -16.35, -0.74, 0.0918, 0, 2, 0, -2),
        (-5.741, -0.04, 0.0, -0.0009, 0, 0, 2, 2),
        (0.255, 0.0, 0.0, 0.0, 0, 0, 2, 1),
        (-411.608, -0.2, 0.0, -0.0124, 0, 0, 2, 0),
        (0.584, 0.84, 0.0, 0.0071, 0, 0, 2, -1),
        (-55.173, -52.14, 0.0, -0.1052, 0, 0, 2, -2),
        (0.254, 0.25, 0.0, -0.0017, 0, 0, 2, -3),
        (0.025, -1.67, 0.0, 0.0031, 0, 0, 2, -4),
        (1.06, 2.96, -0.166, 0.0243, 3, 0, 0, 2),
        (36.124, 50.64, -1.3, 0.6215, 3, 0, 0, 0),
        (-13.193, -16.4, 0.258, -0.1187, 3, 0, 0, -2),
        (-1.187, -0.74, 0.042, 0.0074, 3, 0, 0, -4),
        (-0.293, -0.31, -0.002, 0.0046, 3, 0, 0, -6),
        (-0.29, -1.45, 0.116, -0.0051, 2, 1, 0, 2),
        (-7.649, -10.56, 0.259, -0.1038, 2, 1, 0, 0),
        (-8.627, -7.59, 0.078, -0.0192, 2, 1, 0, -2),
        (-2.74, -2.54, 0.022, 0.0324, 2, 1, 0, -4),
        (1.181, 3.32, -0.212, 0.0213, 2, -1, 0, 2),
        (9.703, 11.67, -0.151, 0.1268, 2, -1, 0, 0),
        (-0.352, -0.37, 0.001, -0.0028, 2, -1, 0, -1),
        (-2.494, -1.17, -0.003, -0.0017, 2, -1, 0, -2),
        (0.36, 0.2, -0.012, -0.0043, 2, -1, 0, -4),
        (-1.167, -1.25, 0.008, -0.0106, 1, 2, 0, 0),
        (-7.412, -6.12, 0.117, 0.0484, 1, 2, 0, -2),
        (-0.311, -0.65, -0.032, 0.0044, 1, 2, 0, -4),
        (0.757, 1.82, -0.105, 0.0112, 1, -2, 0, 2),
        (2.58, 2.32, 0.027, 0.0196, 1, -2, 0, 0),
        (2.533, 2.4, -0.014, -0.0212, 1, -2, 0, -2),
        (-0.344, -0.57, -0.025, 0.0036, 0, 3, 0, -2),
        (-0.992, -0.02, 0.0, 0.0, 1, 0, 2, 2),
        (-45.099, -0.02, 0.0, -0.001, 1, 0, 2, 0),
        (-0.179, -9.52, 0.0, -0.0833, 1, 0, 2, -2),
        (-0.301, -0.33, 0.0, 0.0014, 1, 0, 2, -4),
        (-6.382, -3.37, 0.0, -0.0481, 1, 0, -2, 2),
        (39.528, 85.13, 0.0, -0.7136, 1, 0, -2, 0),
        (9.366, 0.71, 0.0, -0.0112, 1, 0, -2, -2),
        (0.202, 0.02, 0.0, 0.0, 1, 0, -2, -4),
        (0.415, 0.1, 0.0, 0.0013, 0, 1, 2, 0),
        (-2.152, -2.26, 0.0, -0.0066, 0, 1, 2, -2),
        (-1.44, -1.3, 0.0, 0.0014, 0, 1, -2, 2),
        (0.384, -0.04, 0.0, 0.0, 0, 1, -2, -2),
        (1.938, 3.6, -0.145, 0.0401, 4, 0, 0, 0),
        (-0.952, -1.58, 0.052, -0.013, 4, 0, 0, -2),
        (-0.551, -0.94, 0.032, -0.0097, 3, 1, 0, 0),
        (-0.482, -0.57, 0.005, -0.0045, 3, 1, 0, -2),
        (0.681, 0.96, -0.026, 0.0115, 3, -1, 0, 0),
        (-0.297, -0.27, 0.002, -0.0009, 2, 2, 0, -2),
        (0.254, 0.21, -0.003, 0.0, 2, -2, 0, -2),
        (-0.25, -0.22, 0.004, 0.0014, 1, 3, 0, -2),
        (-3.996, 0.0, 0.0, 0.0004, 2, 0, 2, 0),
        (0.557, -0.75, 0.0, -0.009, 2, 0, 2, -2),
        (-0.459, -0.38, 0.0, -0.0053, 2, 0, -2, 2),
        (-1.298, 0.74, 0.0, 0.0004, 2, 0, -2, 0),
        (0.538, 1.14, 0.0, -0.0141, 2, 0, -2, -2),
        (0.263, 0.02, 0.0, 0.0, 1, 1, 2, 0),
        (0.426, 0.07, 0.0, -0.0006, 1, 1, -2, -2),
        (-0.304, 0.03, 0.0, 0.0003, 1, -1, 2, 0),
        (-0.372, -0.19, 0.0, -0.0027, 1, -1, -2, 2),
        (0.418, 0.0, 0.0, 0.0, 0, 0, 4, 0),
        (-0.33, -0.04, 0.0, 0.0, 3, 0, 2, 0),
    ]
    private static let earthLon: [[(Double, Double, Double)]] = [
        [
            (1.75347045673, 0.0, 0.0),
            (0.03341656453, 4.66925680415, 6283.0758499914),
            (0.00034894275, 4.62610242189, 12566.1516999828),
            (3.417572e-05, 2.82886579754, 3.523118349),
            (3.497056e-05, 2.74411783405, 5753.3848848968),
            (3.135899e-05, 3.62767041756, 77713.7714681205),
            (2.676218e-05, 4.41808345438, 7860.4193924392),
            (2.342691e-05, 6.13516214446, 3930.2096962196),
            (1.273165e-05, 2.03709657878, 529.6909650946),
            (1.324294e-05, 0.74246341673, 11506.7697697936),
            (9.01854e-06, 2.04505446477, 26.2983197998),
            (1.199167e-05, 1.10962946234, 1577.3435424478),
            (8.57223e-06, 3.50849152283, 398.1490034082),
            (7.79786e-06, 1.17882681962, 5223.6939198022),
            (9.9025e-06, 5.23268072088, 5884.9268465832),
            (7.53141e-06, 2.53339052847, 5507.5532386674),
            (5.05267e-06, 4.58292599973, 18849.2275499742),
            (4.92392e-06, 4.20505711826, 775.522611324),
            (3.56672e-06, 2.91954114478, 0.0673103028),
            (2.84125e-06, 1.89869240932, 796.2980068164),
            (2.42879e-06, 0.34481445893, 5486.777843175),
            (3.17087e-06, 5.84901948512, 11790.6290886588),
            (2.71112e-06, 0.31486255375, 10977.078804699),
            (2.06217e-06, 4.80646631478, 2544.3144198834),
            (2.05478e-06, 1.86953770281, 5573.1428014331),
            (2.02318e-06, 2.45767790232, 6069.7767545534),
            (1.26225e-06, 1.08295459501, 20.7753954924),
            (1.55516e-06, 0.83306084617, 213.299095438),
        ],
        [
            (6283.0758499914, 0.0, 0.0),
            (0.00206058863, 2.67823455808, 6283.0758499914),
            (4.303419e-05, 2.63512233481, 12566.1516999828),
        ],
        [
            (8.721859e-05, 1.07253635559, 6283.0758499914),
        ],
    ]
    private static let earthLat: [[(Double, Double, Double)]] = [
        [
        ],
        [
            (0.00227777722, 3.4137662053, 6283.0758499914),
            (3.805678e-05, 3.37063423795, 12566.1516999828),
        ],
    ]
    private static let earthRad: [[(Double, Double, Double)]] = [
        [
            (1.00013988784, 0.0, 0.0),
            (0.01670699632, 3.09846350258, 6283.0758499914),
            (0.00013956024, 3.05524609456, 12566.1516999828),
            (3.08372e-05, 5.19846674381, 77713.7714681205),
            (1.628463e-05, 1.17387558054, 5753.3848848968),
            (1.575572e-05, 2.84685214877, 7860.4193924392),
            (9.24799e-06, 5.45292236722, 11506.7697697936),
            (5.42439e-06, 4.56409151453, 3930.2096962196),
            (4.7211e-06, 3.66100022149, 5884.9268465832),
            (8.5831e-07, 1.27079125277, 161000.6857376741),
            (5.7056e-07, 2.01374292245, 83996.84731811189),
            (5.5736e-07, 5.2415979917, 71430.69561812909),
            (1.74844e-06, 3.01193636733, 18849.2275499742),
            (2.43181e-06, 4.2734953079, 11790.6290886588),
        ],
        [
            (0.00103018607, 1.10748968172, 6283.0758499914),
            (1.721238e-05, 1.06442300386, 12566.1516999828),
        ],
        [
            (4.359385e-05, 5.78455133808, 6283.0758499914),
        ],
    ]
}
