// SkySpectrum.swift — the colour of the sky's light in any direction, worked out wavelength by wavelength (the Android
// app's classes/netz/SkySpectrum.kt, commit 19f412c). The numbers (constants, step counts, table sizes) are its own.

import Foundation

/// The colour of the sky's light in any direction, worked out wavelength by wavelength (400-700 nm) through a round Earth's
/// air, as the physical skies of planetariums and games do it:
///  - the air's molecules (Rayleigh, ~lambda^-4: the blue), thinning with height on a scale set by the air's temperature;
///  - the haze (Mie): the day's aerosol optical depth at 550 nm, falling off with height on its scale height, its colour
///    (Angstrom exponent), how much it scatters forward (the whitish glow around the Sun) and how much it absorbs, all by
///    what the haze is (`Optics`, from `SkyAir`);
///  - the ozone layer (the standard profile, peaking at ~22 km, scaled to the day's total), whose Chappuis band takes out
///    orange and yellow: little by day, but the twilight's light crosses so much of it that it makes the blue hour;
///  - the Earth's shadow: air the Sun no longer reaches is lit only by the rest of the sky, so the twilight colours and the
///    shadow's rise come out by themselves;
///  - the light scattered more than once, by S. Hillaire's method ("A Scalable and Production Ready Sky and Atmosphere
///    Rendering Technique", Eurographics 2020): at every height and Sun angle, the light reaching that air from the whole
///    sky and the ground after one scattering, then each higher order gathered the same way from the one before, and a
///    geometric tail. Unlike Hillaire's it is not taken as even all around: it is kept as its first three Legendre terms
///    and scattered on with the molecules' and the haze's own phase functions (the twilight's shadowed air is lit from
///    one side, and passes that light on mostly forward). It depends only on the air, not on where the Sun is, so it is
///    worked out once per air (`of`) and looked up.
/// It gives the light's brightness (cd/m^2) and its colour; the Moon's light is worked out the same way, from its direction.
///
/// The tables are never changed once built, so one may be shared between threads.
final class SkySpectrum: @unchecked Sendable {
    /// The air, as the spectrum needs it: the haze's optical depth at 550 nm, scale height (m), Angstrom exponent, forward
    /// scattering (g) and single-scattering albedo at 440 and 670 nm; the air's temperature (C); the observer's height (m);
    /// the total ozone (Dobson units).
    struct Optics: Hashable, Sendable {
        var aod: Double
        var temperatureC: Double
        var elevationM: Double
        var hazeScaleM: Double = 1_200
        var angstrom: Double = 1.3
        var g: Double = 0.76
        var albedoBlue: Double = 0.9
        var albedoRed: Double = 0.9
        var ozoneDu: Double = 300
    }

    private let r0: Double
    private let g: Double
    /// the air's density (relative to sea level's, for its column: 8 km of sea-level air) every `rhoStepM` up to the top
    private let rho: UnsafeMutablePointer<Double>
    /// the haze's profile (per m: its column is 1) every `rhoStepM`
    private let haze: UnsafeMutablePointer<Double>
    /// per wavelength: Rayleigh (per m at sea level), the haze's extinction and scattering, ozone's absorption
    private let betaR: UnsafeMutablePointer<Double>
    private let betaMe: UnsafeMutablePointer<Double>
    private let betaMs: UnsafeMutablePointer<Double>
    private let betaO: UnsafeMutablePointer<Double>
    private let solar: UnsafeMutablePointer<Double>

    // to the top of the air toward the Sun, from height h with the Sun at cos mu from the zenith: the path through each kind
    // of air (m of sea-level-dense air), on a grid (heights finer low down); NaN: the Sun is below that point's horizon
    private let lutR: UnsafeMutablePointer<Float>
    private let lutM: UnsafeMutablePointer<Float>
    private let lutO: UnsafeMutablePointer<Float>

    /// the light scattered more than once, by height, Sun angle and wavelength: its mean radiance (ln W m^-2 sr^-1 nm^-1)
    private let ms: UnsafeMutablePointer<Float>
    /// and the way it comes from, relative to the mean: `FIELD_TERMS` per entry (see `buildMultipleScattering`)
    private let msDir: UnsafeMutablePointer<Float>

    private init(_ o: Optics) {
        r0 = Self.R + max(0, o.elevationM)
        g = o.g
        let nRho = Self.nRho
        rho = .allocate(capacity: nRho)
        haze = .allocate(capacity: nRho)
        let d = Self.densityProfile(o.temperatureC, o.elevationM), hz = Self.hazeProfile(o.aod, o.hazeScaleM, o.elevationM)
        for i in 0..<nRho { rho[i] = d[i]; haze[i] = hz[i] }
        let nl = Self.NL
        betaR = .allocate(capacity: nl); betaMe = .allocate(capacity: nl); betaMs = .allocate(capacity: nl)
        betaO = .allocate(capacity: nl); solar = .allocate(capacity: nl)
        for l in 0..<nl {
            let lam = Self.L[l]
            betaR[l] = 0.0088 * pow(lam / 1000, -4.05) / 8000.0 // per m at sea level
            betaMe[l] = max(0, o.aod) * pow(lam / 550, -o.angstrom)
            let f = max(0, min(1, (lam - 440) / (670 - 440)))
            betaMs[l] = (o.albedoBlue + (o.albedoRed - o.albedoBlue) * f) * betaMe[l]
            betaO[l] = Self.OZONE_XS[l] * o.ozoneDu * Self.DOBSON_CM2 / Self.OZONE_THICKNESS_M
            solar[l] = Self.SOLAR[l]
        }
        let nLut = Self.NH * Self.NM
        lutR = .allocate(capacity: nLut); lutM = .allocate(capacity: nLut); lutO = .allocate(capacity: nLut)
        lutR.initialize(repeating: 0, count: nLut); lutM.initialize(repeating: 0, count: nLut); lutO.initialize(repeating: 0, count: nLut)
        ms = .allocate(capacity: Self.NHM * Self.NMM * nl)
        msDir = .allocate(capacity: Self.NHM * Self.NMM * nl * Self.FIELD_TERMS)

        let R = Self.R, TOP = Self.TOP, NM = Self.NM
        DispatchQueue.concurrentPerform(iterations: Self.NH) { i in
            let h = Self.hOf(i)
            for j in 0..<NM {
                let mu = Self.muOf(j)
                let k = i * NM + j
                let r = R + h
                // the Sun's ray from here meets the ground: in the Earth's shadow
                if mu < 0 && r * (1 - mu * mu).squareRoot() < R { lutR[k] = .nan; continue }
                let b = r * mu
                let len = -b + (b * b - (r * r - TOP * TOP)).squareRoot()
                var dR = 0.0, dM = 0.0, dO = 0.0
                let n = 96
                for s in 0..<n {
                    let t = (Double(s) + 0.5) / Double(n) * len
                    let hs = (r * r + t * t + 2 * r * t * mu).squareRoot() - R
                    let ds = len / Double(n)
                    dR += rhoR(hs) * ds; dM += rhoM(hs) * ds; dO += Self.ozone(hs) * ds
                }
                lutR[k] = Float(dR); lutM[k] = Float(dM); lutO[k] = Float(dO)
            }
        }
        buildMultipleScattering()
    }

    deinit {
        rho.deallocate(); haze.deallocate()
        betaR.deallocate(); betaMe.deallocate(); betaMs.deallocate(); betaO.deallocate(); solar.deallocate()
        lutR.deallocate(); lutM.deallocate(); lutO.deallocate(); ms.deallocate(); msDir.deallocate()
    }

    @inline(__always) private func rhoR(_ h: Double) -> Double {
        let f = min(max(h, 0), Self.TOP - Self.R - 1) / Self.rhoStepM
        let i = Int(f)
        return rho[i] + (rho[i + 1] - rho[i]) * (f - Double(i))
    }

    @inline(__always) private func rhoM(_ h: Double) -> Double {
        let f = min(max(h, 0), Self.TOP - Self.R - 1) / Self.rhoStepM
        let i = Int(f)
        return haze[i] + (haze[i + 1] - haze[i]) * (f - Double(i))
    }

    /// The table of light scattered more than once: at height h with the Sun at cos mu from the zenith, the light reaching
    /// that air from all around, from every order of scattering from the second up. The second order is Hillaire's
    /// (sunlight scattered once, toward here, from all around, plus the lit ground's), but scattered with the molecules' and
    /// the haze's own phase functions rather than evenly; each higher order is gathered the same way from the order before,
    /// looked up where it was scattered, so light scattered high in the still-sunlit air reaches the air in the Earth's
    /// shadow below, as in the deep twilight it does (a local series, Hillaire's L2 / (1 - f), leaves most of that out). The
    /// orders past the last gathered are added as a geometric series of the last two.
    ///
    /// Not only how much light, but from where: in the deep twilight the air in the Earth's shadow is lit from one side, by
    /// the still sunlit air toward the Sun, and passes that light on mostly forward (the haze strongly, the molecules 1.5
    /// times as much as sideways). Taken as even all around (Hillaire's simplification, harmless by day) the sky above the
    /// glow came out 3-6 times too dark against libRadtran. So the light around each point is kept as its first three
    /// Legendre terms (the mean, the dipole and the quadrupole, in the frame of the point's up and the Sun's side), and each
    /// scattering takes from them by the Funk-Hecke theorem: a phase function whose Legendre moments are chi_l passes on
    /// chi_l of the l-th term. The molecules' (Rayleigh) are 1, 0, 0.1; the haze's (Henyey-Greenstein) 1, g, g^2.
    private func buildMultipleScattering() {
        let size = Self.NHM * Self.NMM * Self.NL
        let FIELD_STRIDE = Self.FIELD_STRIDE, FIELD_TERMS = Self.FIELD_TERMS, MS_FLOOR = Self.MS_FLOOR
        var total = [Double](repeating: 0, count: size * FIELD_STRIDE)
        var cur: [Double]? = nil
        var prev: [Double]? = nil
        // what each height's surroundings are, worked out once for every Sun angle and order
        var fineAround = [Around?](repeating: nil, count: Self.NHM)
        var evenAround = [Around?](repeating: nil, count: Self.NHM)
        fineAround.withUnsafeMutableBufferPointer { f in evenAround.withUnsafeMutableBufferPointer { e in
            let fp = f.baseAddress!, ep = e.baseAddress!
            DispatchQueue.concurrentPerform(iterations: Self.NHM) { fp[$0] = around($0, Self.FINE); ep[$0] = around($0, Self.SPHERE) }
        } }
        let fine = fineAround.map { $0! }
        let even = evenAround.map { $0! }
        for order in 2...Self.MS_ORDERS {
            var next = [Double](repeating: 0, count: size * FIELD_STRIDE)
            let arounds = order == 2 ? fine : even
            if let c = cur {
                c.withUnsafeBufferPointer { src in gather(src.baseAddress, &next, arounds) }
            } else {
                gather(nil, &next, arounds)
            }
            for k in 0..<next.count { total[k] += next[k] }
            prev = cur; cur = next
        }
        // the rest: each further order about the last's share of the one before
        let c = cur!, p = prev!
        for k in 0..<size {
            let b = k * FIELD_STRIDE
            let q = p[b] > 0 ? max(0, min(0.9, c[b] / p[b])) : 0
            let tail = q / (1 - q)
            for j in 0..<FIELD_STRIDE { total[b + j] += c[b + j] * tail }
            // kept as a logarithm: across the Earth's shadow it falls by orders of magnitude within a cell, which a straight
            // interpolation would overstate; the way it comes from relative to it, which stays in bounds
            let l0 = total[b]
            ms[k] = Float(log(max(l0, MS_FLOOR)))
            for j in 0..<FIELD_TERMS {
                msDir[k * FIELD_TERMS + j] = l0 > MS_FLOOR ? Float(total[b + 1 + j] / l0) : (2...4).contains(j) ? Float(1) / 3 : 0
            }
        }
    }

    /// The air around one height of the table, looked at along each of dirs' directions: at each step, where it is (its
    /// height, and its up direction, whose x and z give the Sun's angle there for any Sun in the x-z plane and, with y, the
    /// way the light there leaves toward here) and how much its molecules and its haze scatter toward here, dimmed on the
    /// way (per wavelength); and where a direction meets the ground, the same for the ground. None of it depends on the Sun,
    /// so every Sun angle and every order uses the same.
    private final class Around {
        let dirs: Directions
        let cx: UnsafeMutablePointer<Double>, cy: UnsafeMutablePointer<Double>, cz: UnsafeMutablePointer<Double>
        let h: UnsafeMutablePointer<Double>, scR: UnsafeMutablePointer<Double>, scM: UnsafeMutablePointer<Double>
        let ground: UnsafeMutablePointer<Bool>, gx: UnsafeMutablePointer<Double>, gz: UnsafeMutablePointer<Double>
        let tg: UnsafeMutablePointer<Double>
        init(_ dirs: Directions) {
            self.dirs = dirs
            let nd = dirs.d.count, n = nd * SkySpectrum.NS, NL = SkySpectrum.NL
            func zeros(_ c: Int) -> UnsafeMutablePointer<Double> {
                let p = UnsafeMutablePointer<Double>.allocate(capacity: c); p.initialize(repeating: 0, count: c); return p
            }
            cx = zeros(n); cy = zeros(n); cz = zeros(n); h = zeros(n)
            scR = zeros(n * NL); scM = zeros(n * NL)
            ground = .allocate(capacity: nd); ground.initialize(repeating: false, count: nd)
            gx = zeros(nd); gz = zeros(nd)
            tg = zeros(nd * NL)
        }
        deinit {
            cx.deallocate(); cy.deallocate(); cz.deallocate(); h.deallocate(); scR.deallocate(); scM.deallocate()
            ground.deallocate(); gx.deallocate(); gz.deallocate(); tg.deallocate()
        }
    }

    private func around(_ i: Int, _ dirs: Directions) -> Around {
        let R = Self.R, TOP = Self.TOP, NS = Self.NS, NL = Self.NL
        let r = R + Self.hOfMs(i)
        let out = Around(dirs)
        for (di, d) in dirs.d.enumerated() {
            let b = r * d[2]
            let disc = b * b - (r * r - R * R)
            let hitsGround = d[2] < 0 && disc >= 0
            let len = hitsGround ? -b - disc.squareRoot() : -b + (b * b - (r * r - TOP * TOP)).squareRoot()
            let ds = len / Double(NS)
            var vR = 0.0, vM = 0.0, vO = 0.0
            for s in 0..<NS {
                let t = (Double(s) + 0.5) * ds
                let px = d[0] * t, py = d[1] * t, pz = r + d[2] * t
                let ry = (px * px + py * py + pz * pz).squareRoot()
                let h = ry - R
                let rhoR = rhoR(h), rhoM = rhoM(h), rhoO = Self.ozone(h)
                let aR = vR + rhoR * ds / 2, aM = vM + rhoM * ds / 2, aO = vO + rhoO * ds / 2
                vR += rhoR * ds; vM += rhoM * ds; vO += rhoO * ds
                let k = di * NS + s
                out.cx[k] = px / ry; out.cy[k] = py / ry; out.cz[k] = pz / ry; out.h[k] = h
                for l in 0..<NL {
                    let t2 = exp(-(betaR[l] * aR + betaMe[l] * aM + betaO[l] * aO)) * ds
                    out.scR[k * NL + l] = betaR[l] * rhoR * t2
                    out.scM[k * NL + l] = betaMs[l] * rhoM * t2
                }
            }
            if hitsGround {
                let px = d[0] * len, py = d[1] * len, pz = r + d[2] * len
                let rg = (px * px + py * py + pz * pz).squareRoot()
                out.ground[di] = true; out.gx[di] = px / rg; out.gz[di] = pz / rg
                for l in 0..<NL { out.tg[di * NL + l] = exp(-(betaR[l] * vR + betaMe[l] * vM + betaO[l] * vO)) }
            }
        }
        return out
    }

    /// One order of scattering into out (by cell and wavelength, `FIELD_STRIDE` numbers each: the light reaching that air,
    /// as its mean and the way it comes from): from sunlight scattered once (src nil) or from the previous order's light
    /// src, scattered by the molecules' and the haze's phase functions; plus the ground's reflection of either (a Lambertian
    /// ground under a sky of mean radiance J and dipole m: pi (J + 2 m_up)). The cells are shared out among the device's
    /// cores.
    private func gather(_ src: UnsafePointer<Double>?, _ out: inout [Double], _ arounds: [Around]) {
        let NL = Self.NL, NMM = Self.NMM, NS = Self.NS, GROUND_ALBEDO = Self.GROUND_ALBEDO
        let g = self.g, g2 = g * g
        let dirs = arounds[0].dirs
        let nd = dirs.d.count
        let row = NMM * NL
        let s = Self.FIELD_STRIDE
        out.withUnsafeMutableBufferPointer { ob in
            let outP = ob.baseAddress!
            DispatchQueue.concurrentPerform(iterations: Self.NHM * NMM) { cell in
                let a = arounds[cell / NMM]
                let mu = -1 + 2.0 * Double(cell % NMM) / Double(NMM - 1)
                let sx = max(0, 1 - mu * mu).squareRoot(), sz = mu
                var sp = (0.0, 0.0, 0.0)
                var w = (0.0, 0.0, 0.0, 0.0)
                var v = (0.0, 0.0, 0.0)
                let ld = UnsafeMutablePointer<Double>.allocate(capacity: nd * NL)
                ld.initialize(repeating: 0, count: nd * NL)
                let acc = outP + cell * NL * s
                defer { ld.deallocate() }
                for di in 0..<nd {
                    let d = dirs.d[di]
                    let o = di * NL
                    // sunlight scattered once toward here: the angle between the Sun and this direction
                    let cosSun = d[0] * sx + d[2] * sz
                    let phR = 3 / (16 * Double.pi) * (1 + cosSun * cosSun)
                    let phM = (1 - g2) / (4 * Double.pi * pow(1 + g2 - 2 * g * cosSun, 1.5))
                    for st in 0..<NS {
                        let k = di * NS + st
                        let q = k * NL
                        let ux = a.cx[k], uz = a.cz[k]
                        let muP = ux * sx + uz * sz
                        let h = a.h[k]
                        guard let src = src else {
                            let lit = sunPath(h, muP, &sp)
                            if lit <= 0 { continue }
                            for l in 0..<NL {
                                ld[o + l] += (a.scR[q + l] * phR + a.scM[q + l] * phM) * lit * exp(-(betaR[l] * sp.0 + betaMe[l] * sp.1 + betaO[l] * sp.2)) * solar[l]
                            }
                            continue
                        }
                        let c = msCorners(h, muP, &w)
                        // this direction in that point's frame (its up, and toward the Sun's side), as the weights of the
                        // dipole and the second moments in the light's first and second Legendre terms toward here
                        localDirection(d[0], d[1], d[2], ux, a.cy[k], uz, sx, 0, sz, muP, &v)
                        let e0 = 3 * v.0, e1 = 3 * v.2
                        let q0 = 7.5 * v.0 * v.0, q1 = 7.5 * v.1 * v.1, q2 = 7.5 * v.2 * v.2, q3 = 15 * v.0 * v.2
                        for l in 0..<NL {
                            var l0 = 0.0, l1 = 0.0, l2 = 0.0
                            for n in 0..<4 {
                                let wt = n == 0 ? w.0 : n == 1 ? w.1 : n == 2 ? w.2 : w.3
                                if wt == 0 { continue }
                                let b = (c + (n & 1 != 0 ? NL : 0) + (n & 2 != 0 ? row : 0) + l) * s
                                l0 += wt * src[b]
                                l1 += wt * (e0 * src[b + 1] + e1 * src[b + 2])
                                l2 += wt * (q0 * src[b + 3] + q1 * src[b + 4] + q2 * src[b + 5] + q3 * src[b + 6])
                            }
                            if l0 <= 0 { continue }
                            l2 -= 2.5 * l0
                            ld[o + l] += a.scR[q + l] * max(0, l0 + 0.1 * l2) + a.scM[q + l] * max(0, l0 + g * l1 + g2 * l2)
                        }
                    }
                    // the ground where this direction meets it, reflecting evenly what reaches it: the Sun's light, or the
                    // sky's of the order before
                    if !a.ground[di] { continue }
                    let muG = a.gx[di] * sx + a.gz[di] * sz
                    if let src = src {
                        let c = msCorners(0, muG, &w)
                        for l in 0..<NL {
                            var e = 0.0
                            for n in 0..<4 {
                                let wt = n == 0 ? w.0 : n == 1 ? w.1 : n == 2 ? w.2 : w.3
                                let b = (c + (n & 1 != 0 ? NL : 0) + (n & 2 != 0 ? row : 0) + l) * s
                                e += wt * (src[b] + 2 * src[b + 2])
                            }
                            ld[o + l] += a.tg[o + l] * GROUND_ALBEDO * max(0, e)
                        }
                    } else {
                        let lit = muG > 0 ? sunPath(0, muG, &sp) : 0
                        if lit > 0 {
                            for l in 0..<NL {
                                ld[o + l] += a.tg[o + l] * lit * exp(-(betaR[l] * sp.0 + betaMe[l] * sp.1 + betaO[l] * sp.2)) * solar[l] * muG * GROUND_ALBEDO / .pi
                            }
                        }
                    }
                }
                // the light all around, as its mean, dipole (x, z) and second moments (xx, yy, zz, xz)
                for di in 0..<nd {
                    let d = dirs.d[di]
                    let x = d[0], y = d[1], z = d[2]
                    let o = di * NL
                    let wt = dirs.w[di]
                    for l in 0..<NL {
                        let rad = ld[o + l] * wt
                        if rad == 0 { continue }
                        let b = l * s
                        acc[b] += rad
                        acc[b + 1] += rad * x; acc[b + 2] += rad * z
                        acc[b + 3] += rad * x * x; acc[b + 4] += rad * y * y; acc[b + 5] += rad * z * z; acc[b + 6] += rad * x * z
                    }
                }
            }
        }
    }

    /// The light from direction d (unit, east-north-up; below the horizon: as far above it) with the Sun toward sun, as CIE
    /// XYZ, Y in cd/m^2 (this model's scale).
    func xyz(_ d: SIMD3<Double>, _ sun: SIMD3<Double>) -> SIMD3<Double> { Self.toXyz(spectrum(d, sun)) }

    /// The same for moonlight: the Moon toward moon, its light share of the Sun's (V band); the Moon reflects red light a
    /// little better than blue (its reflectance rises about in proportion to the wavelength).
    func xyz(_ d: SIMD3<Double>, moon: SIMD3<Double>, share: Double) -> SIMD3<Double> {
        var s = spectrum(d, moon)
        for l in 0..<Self.NL { s[l] *= share * Self.MOON_TINT[l] }
        return Self.toXyz(s)
    }

    private func spectrum(_ d0: SIMD3<Double>, _ sun: SIMD3<Double>) -> [Double] {
        let NL = Self.NL, NMM = Self.NMM, NV = Self.NV, R = Self.R, TOP = Self.TOP, FIELD_TERMS = Self.FIELD_TERMS
        var out = [Double](repeating: 0, count: NL)
        let d = SIMD3(d0.x, d0.y, abs(d0.z))
        let b = r0 * d.z
        let len = -b + (b * b - (r0 * r0 - TOP * TOP)).squareRoot()
        let cosT = d.x * sun.x + d.y * sun.y + d.z * sun.z
        let pR = 3 / (16 * Double.pi) * (1 + cosT * cosT)
        let pM = (1 - g * g) / (4 * Double.pi * pow(1 + g * g - 2 * g * cosT, 1.5))
        var sp = (0.0, 0.0, 0.0)
        var w = (0.0, 0.0, 0.0, 0.0)
        var v = (0.0, 0.0, 0.0)
        var vR = 0.0, vM = 0.0, vO = 0.0
        var prev = 0.0
        out.withUnsafeMutableBufferPointer { out in
            for s in 1...NV {
                // samples closer together near the eye, where the air is dense
                let u = Double(s) / Double(NV)
                let t1 = len * u * u
                let ds = t1 - prev
                let t = prev + ds / 2
                prev = t1
                let px = d.x * t, py = d.y * t, pz = r0 + d.z * t
                let r = (px * px + py * py + pz * pz).squareRoot()
                let h = r - R
                let rhoR = rhoR(h), rhoM = rhoM(h), rhoO = Self.ozone(h)
                // the view's path to the midpoint
                let aR = vR + rhoR * ds / 2, aM = vM + rhoM * ds / 2, aO = vO + rhoO * ds / 2
                vR += rhoR * ds; vM += rhoM * ds; vO += rhoO * ds
                let mu = (px * sun.x + py * sun.y + pz * sun.z) / r
                let lit = sunPath(h, mu, &sp)
                let k = msCorners(h, mu, &w)
                // the line of sight in this point's frame, for the way the many-times-scattered light comes from
                localDirection(d.x, d.y, d.z, px / r, py / r, pz / r, sun.x, sun.y, sun.z, mu, &v)
                let e0 = 3 * v.0, e1 = 3 * v.2
                let q0 = 7.5 * v.0 * v.0, q1 = 7.5 * v.1 * v.1, q2 = 7.5 * v.2 * v.2, q3 = 15 * v.0 * v.2
                for l in 0..<NL {
                    let tv = betaR[l] * aR + betaMe[l] * aM + betaO[l] * aO
                    if tv > 50 { continue }
                    let e = exp(-tv) * ds
                    let msL = exp(w.0 * Double(ms[k + l]) + w.1 * Double(ms[k + NL + l]) + w.2 * Double(ms[k + NMM * NL + l]) + w.3 * Double(ms[k + NMM * NL + NL + l]))
                    var l1 = 0.0, l2 = -2.5
                    for n in 0..<4 {
                        let wt = n == 0 ? w.0 : n == 1 ? w.1 : n == 2 ? w.2 : w.3
                        let b = (k + (n & 1 != 0 ? NL : 0) + (n & 2 != 0 ? NMM * NL : 0) + l) * FIELD_TERMS
                        l1 += wt * (e0 * Double(msDir[b]) + e1 * Double(msDir[b + 1]))
                        l2 += wt * (q0 * Double(msDir[b + 2]) + q1 * Double(msDir[b + 3]) + q2 * Double(msDir[b + 4]) + q3 * Double(msDir[b + 5]))
                    }
                    var add = (betaR[l] * rhoR * max(0, 1 + 0.1 * l2) + betaMs[l] * rhoM * max(0, 1 + g * l1 + g * g * l2)) * msL
                    if lit > 0 {
                        let ts = betaR[l] * sp.0 + betaMe[l] * sp.1 + betaO[l] * sp.2
                        if ts < 50 { add += lit * solar[l] * (betaR[l] * rhoR * pR + betaMs[l] * rhoM * pM) * exp(-ts) }
                    }
                    out[l] += add * e
                }
            }
        }
        return out
    }

    /// A direction (x, y, z) in a point's own frame, into out: z its up (ux, uy, uz), x toward the Sun's side (the Sun
    /// (sx, sy, sz) is at cos mu from its up), y across. Straight under or over the Sun any x will do (the light is the same
    /// all round there).
    @inline(__always) private func localDirection(_ x: Double, _ y: Double, _ z: Double, _ ux: Double, _ uy: Double, _ uz: Double,
                                                  _ sx: Double, _ sy: Double, _ sz: Double, _ mu: Double,
                                                  _ out: inout (Double, Double, Double)) {
        var ax = sx - mu * ux, ay = sy - mu * uy, az = sz - mu * uz
        var n = (ax * ax + ay * ay + az * az).squareRoot()
        if n < 1e-9 {
            // any horizontal direction there
            ax = uz; ay = 0; az = -ux; n = (ax * ax + az * az).squareRoot()
            if n < 1e-9 { ax = 1; ay = 0; az = 0; n = 1 }
        }
        ax /= n; ay /= n; az /= n
        let bx = uy * az - uz * ay, by = uz * ax - ux * az, bz = ux * ay - uy * ax
        out = (x * ax + y * ay + z * az, x * bx + y * by + z * bz, x * ux + y * uy + z * uz)
    }

    /// The multiple-scattering table's corner (index of its first wavelength) for h, mu, with the bilinear weights into w.
    @inline(__always) private func msCorners(_ h: Double, _ mu: Double, _ w: inout (Double, Double, Double, Double)) -> Int {
        let NHM = Self.NHM, NMM = Self.NMM
        let fi = (min(max(h, 0), Self.TOP - Self.R) / (Self.TOP - Self.R)).squareRoot() * Double(NHM - 1)
        let fj = (max(-1, min(1, mu)) + 1) / 2 * Double(NMM - 1)
        let i = min(Int(fi), NHM - 2), j = min(Int(fj), NMM - 2)
        let a = fi - Double(i), c = fj - Double(j)
        w = ((1 - a) * (1 - c), (1 - a) * c, a * (1 - c), a * c)
        return (i * NMM + j) * Self.NL
    }

    /// The path to the Sun from height h with the Sun at cos mu from the zenith, bilinear in the table, into out; returns
    /// how much of the point is lit (the lit corners' share: the shadow's edge fades rather than stepping), 0 in the shadow.
    @inline(__always) private func sunPath(_ h: Double, _ mu: Double, _ out: inout (Double, Double, Double)) -> Double {
        let NH = Self.NH, NM = Self.NM
        let fi = Self.hIndex(min(max(h, 0), Self.TOP - Self.R))
        let fj = (mu - Self.MU_MIN) / (1 - Self.MU_MIN) * Double(NM - 1)
        if !(fj >= 0) { return 0 }
        let i = min(Int(fi), NH - 2), j = min(Int(fj), NM - 2)
        let a = fi - Double(i), c = min(fj - Double(j), 1)
        var wSum = 0.0
        var o0 = 0.0, o1 = 0.0, o2 = 0.0
        for di in 0...1 {
            for dj in 0...1 {
                let k = (i + di) * NM + j + dj
                let wt = (di == 0 ? 1 - a : a) * (dj == 0 ? 1 - c : c)
                if lutR[k].isNaN { continue }
                o0 += wt * Double(lutR[k]); o1 += wt * Double(lutM[k]); o2 += wt * Double(lutO[k]); wSum += wt
            }
        }
        if wSum <= 0 { out = (0, 0, 0); return 0 }
        out = (o0 / wSum, o1 / wSum, o2 / wSum)
        return wSum
    }

    // MARK: - Shared

    /// The colour (CIE xy) of lamplight as the sky glows with it: lamps of colour temperature lampK (as a black body),
    /// scattered by the air (Rayleigh) and the haze (aod at 550 nm, Angstrom exponent) in proportion to each one's optical
    /// depth: the blue is scattered more, so the glow is bluer than the lamps.
    static func skyglowXy(lampK: Double, aod: Double, angstrom: Double) -> (x: Double, y: Double) {
        let s = (0..<NL).map { i -> Double in
            let um = L[i] / 1000
            let planck = 1 / (pow(um, 5) * (exp(14_388.0 / (um * lampK)) - 1))
            return planck * (0.0088 * pow(um, -4.05) + max(0, aod) * pow(L[i] / 550, -angstrom))
        }
        let c = toXyz(s)
        let t = c.x + c.y + c.z
        return (c.x / t, c.y / t)
    }

    /// A spectrum at `L` as CIE XYZ (Y in cd/m^2 for radiance in W m^-2 sr^-1 nm^-1).
    static func toXyz(_ s: [Double]) -> SIMD3<Double> {
        var X = 0.0, Y = 0.0, Z = 0.0
        for l in 0..<NL { X += s[l] * CIE_X[l]; Y += s[l] * CIE_Y[l]; Z += s[l] * CIE_Z[l] }
        return SIMD3(X * LUMEN, Y * LUMEN, Z * LUMEN)
    }

    /// How many airs' tables are kept: the horizon view goes between a day's sunrise and sunset air (and back).
    private static let KEPT = 4
    private static let lock = NSLock()
    /// most recently used last
    private static var kept: [(Optics, SkySpectrum)] = []

    /// The tables for an air (the last few are kept: the air changes far less often than the Sun moves).
    static func of(_ optics: Optics) -> SkySpectrum {
        lock.lock(); defer { lock.unlock() }
        if let i = kept.firstIndex(where: { $0.0 == optics }) {
            let e = kept.remove(at: i)
            kept.append(e)
            return e.1
        }
        let s = SkySpectrum(optics)
        kept.append((optics, s))
        if kept.count > KEPT { kept.removeFirst() }
        return s
    }

    private static let rhoStepM = 100.0
    private static let nRho = Int((TOP - R) / rhoStepM) + 1

    /// The air's density with height, as the U.S. Standard Atmosphere (1976) has its temperature (falling 6.5 K / km from
    /// the day's, at the observer, to the tropopause at -56.5 C, then the stratosphere's and mesosphere's layers) and the
    /// barometric law; scaled so that its column is the standard one (8 km of sea-level air, the Rayleigh optical depth's).
    /// The cold stratosphere's air is half as dense at 30 km as an even temperature would make it: what the twilight sky,
    /// lit only from above ~15 km, and the Sun's grazing rays cross.
    private static func densityProfile(_ temperatureC: Double, _ elevationM: Double) -> [Double] {
        let n = nRho
        let t0 = temperatureC + 273.15 + 0.0065 * max(0, elevationM) // at sea level
        func temperature(_ hKm: Double) -> Double {
            let trop = max(1, (t0 - 216.65) / 6.5)
            if hKm < trop { return t0 - 6.5 * hKm }
            if hKm < 20 { return 216.65 }
            if hKm < 32 { return 216.65 + (hKm - 20) }
            if hKm < 47 { return 228.65 + 2.8 * (hKm - 32) }
            if hKm < 51 { return 270.65 }
            if hKm < 71 { return 270.65 - 2.8 * (hKm - 51) }
            if hKm < 86 { return 214.65 - 2.0 * (hKm - 71) }
            return 184.65
        }
        var out = [Double](repeating: 0, count: n)
        // d ln(rho) / dh = -(g M / (R T) + d ln T / dh)
        var lnRho = 0.0
        var tPrev = temperature(0)
        out[0] = 1
        for i in 1..<n {
            let hKm = Double(i) * rhoStepM / 1000
            let t = temperature(hKm)
            let tMid = (t + tPrev) / 2
            lnRho += -(0.0341632 / tMid) * rhoStepM - log(t / tPrev)
            out[i] = exp(lnRho)
            tPrev = t
        }
        var column = 0.0
        for i in 0..<(n - 1) { column += (out[i] + out[i + 1]) / 2 * rhoStepM }
        let k = 8000.0 / column
        for i in 0..<n { out[i] *= k }
        return out
    }

    /// The haze above the troposphere (extinction at 550 nm, per km, by height in km): the stratosphere's background layer
    /// (the Junge layer, when no volcano has added to it; ~0.007 in all) and the upper atmosphere's thin dust above it, as
    /// the AFGL / MODTRAN standard profiles (Shettle 1989, spring-summer) have them. The same every day: the surface's haze
    /// does not reach it.
    private static let STRATOSPHERE_KM: [Double] = [10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 30, 35, 40,
                                                    45, 50, 70, 100]
    private static let STRATOSPHERE_EXT: [Double] = [0.0, 7.99e-4, 6.41e-4, 5.17e-4, 4.42e-4, 3.95e-4, 3.82e-4, 4.25e-4, 5.20e-4,
                                                     5.81e-4, 5.89e-4, 5.02e-4, 4.20e-4, 3.00e-4, 1.98e-4, 1.31e-4, 3.32e-5, 1.64e-5,
                                                     7.99e-6, 4.01e-6, 2.10e-6, 1.60e-7, 1e-9]
    /// the share of the rest above the boundary layer (the free troposphere, 2-10 km), and its scale height (m)
    private static let FREE_TROPOSPHERE_SHARE = 0.3
    private static let FREE_TROPOSPHERE_SCALE_M = 2_700.0

    /// the stratosphere's haze (per m) at height h (m): straight between the table's heights, exponential above 25 km
    private static func stratosphere(_ h: Double) -> Double {
        let km = h / 1000
        if km <= STRATOSPHERE_KM[0] || km >= STRATOSPHERE_KM[STRATOSPHERE_KM.count - 1] { return 0 }
        var i = 0
        while STRATOSPHERE_KM[i + 1] < km { i += 1 }
        let f = (km - STRATOSPHERE_KM[i]) / (STRATOSPHERE_KM[i + 1] - STRATOSPHERE_KM[i])
        let a = STRATOSPHERE_EXT[i], b = STRATOSPHERE_EXT[i + 1]
        let v = km > 25 && a > 0 && b > 0 ? a * pow(b / a, f) : a + (b - a) * f
        return v / 1000
    }

    /// Where the haze is, by height above sea level (per m; its column is 1), as measured climatologies have it (and the
    /// AFGL / MODTRAN standard profiles, libRadtran's): most in the boundary layer, falling off from the ground on the day's
    /// scale height; some in the free troposphere above (30%, on ~2.7 km); and the stratosphere's thin background haze and
    /// the upper atmosphere's dust above that. Those last are little, but they are still sunlit long after the low air is
    /// in the Earth's shadow, and scatter forward: much of the deep twilight's glow over where the Sun is.
    private static func hazeProfile(_ aod: Double, _ scaleM: Double, _ elevationM: Double) -> [Double] {
        let n = nRho
        let ground = max(0, elevationM)
        let strat = (0..<n).map { stratosphere(Double($0) * rhoStepM) }
        var stratAod = 0.0
        for i in 0..<(n - 1) { stratAod += (strat[i] + strat[i + 1]) / 2 * rhoStepM }
        // the stratosphere's share of the day's haze (at most half, for the very clearest air)
        let s = aod <= 0 ? 0 : min(0.5, stratAod / aod)
        let ft = (1 - s) * FREE_TROPOSPHERE_SHARE
        let bl = 1 - s - ft
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let above = Double(i) * rhoStepM - ground
            var v = stratAod > 0 ? s * strat[i] / stratAod : 0
            if above >= 0 {
                v += bl * exp(-above / scaleM) / scaleM + ft * exp(-above / FREE_TROPOSPHERE_SCALE_M) / FREE_TROPOSPHERE_SCALE_M
            }
            out[i] = v
        }
        return out
    }

    /// 683 lm/W times the 20 nm step: the sums to cd/m^2
    private static let LUMEN = 683.0 * 20
    private static let R = 6_371_000.0
    /// the air's top: high enough that its thin last layers still catch the deep twilight's light
    private static let TOP = R + 100_000.0
    /// the ground's reflectance (land on average)
    private static let GROUND_ALBEDO = 0.15
    private static let PU = 1 / (4 * Double.pi)
    /// a Dobson unit of ozone (molecules per cm^2)
    private static let DOBSON_CM2 = 2.687e16
    /// The ozone's density by height, relative to its peak, every 2 km from 0 to 60 km: the U.S. Standard Atmosphere's
    /// (AFGL) profile, peaking at ~22 km, with a little in the troposphere and a tail to ~45 km (the deep twilight's light
    /// grazes through that tail); scaled to the day's column. OZONE_THICKNESS_M: its column, in metres of peak density.
    private static let OZONE_PROFILE: [Double] = [0.138, 0.138, 0.118, 0.115, 0.133, 0.231, 0.410, 0.487, 0.615, 0.820, 0.974,
                                                  1.000, 0.923, 0.791, 0.638, 0.513, 0.407, 0.321, 0.248, 0.183, 0.124, 0.084,
                                                  0.056, 0.036, 0.022, 0.014, 0.010, 0.006, 0.004, 0.003, 0.001]
    private static let OZONE_THICKNESS_M = 18_988.0
    /// the profile as a raw copy, so the hot loops skip the array's checks
    private static let ozoneTable: UnsafeMutablePointer<Double> = {
        let p = UnsafeMutablePointer<Double>.allocate(capacity: OZONE_PROFILE.count)
        for i in 0..<OZONE_PROFILE.count { p[i] = OZONE_PROFILE[i] }
        return p
    }()
    private static let ozoneCount = OZONE_PROFILE.count

    @inline(__always) private static func ozone(_ h: Double) -> Double {
        let f = h / 2_000
        let p = ozoneTable
        if f <= 0 { return p[0] }
        let i = Int(f)
        if i >= ozoneCount - 1 { return 0 }
        return p[i] + (p[i + 1] - p[i]) * (f - Double(i))
    }

    /// steps along a line of sight
    private static let NV = 24
    /// the path-to-the-Sun table: heights x Sun angles
    private static let NH = 48
    private static let NM = 160
    private static let MU_MIN = -0.5
    private static func hOf(_ i: Int) -> Double { let u = Double(i) / Double(NH - 1); return u * u * (TOP - R) }
    @inline(__always) private static func hIndex(_ h: Double) -> Double { (h / (TOP - R)).squareRoot() * Double(NH - 1) }
    private static func muOf(_ j: Int) -> Double { MU_MIN + (1 - MU_MIN) * Double(j) / Double(NM - 1) }

    /// the multiple-scattering table: heights x Sun angles, directions around each point, steps along each
    private static let NHM = 12
    private static let NMM = 48
    /// the least multiple-scattered light kept (W m^-2 sr^-1 nm^-1): far below a starlit sky's
    private static let MS_FLOOR = 1e-30
    private static let NS = 16
    /// the orders of scattering gathered one by one (the rest as a series)
    private static let MS_ORDERS = 5
    /// The way the many-times-scattered light comes from, per table entry, relative to its mean radiance: its dipole
    /// (x, z) and its second moments (xx, yy, zz, xz) in the point's frame (z up, x toward the Sun's side). The rest
    /// (y, xy, yz) is nothing by symmetry: the Sun is in the x-z plane.
    private static let FIELD_TERMS = 6
    /// an order's light by cell and wavelength: the mean radiance, then the `FIELD_TERMS` (not relative: as gathered)
    private static let FIELD_STRIDE = 1 + FIELD_TERMS
    private static let SPHERE_N = 36
    /// the second order's directions: elevations x azimuths over half the sphere
    private static let FINE_ELEVATIONS = 12
    private static let FINE_AZIMUTHS = 6
    private static func hOfMs(_ i: Int) -> Double { let u = Double(i) / Double(NHM - 1); return u * u * (TOP - R) }

    /// directions around a point and the share of the sphere each stands for (summing to 1)
    private struct Directions {
        let d: [[Double]]
        let w: [Double]
    }

    /// directions spread evenly over the sphere (a Fibonacci lattice): for the third order up, lit from all around
    private static let SPHERE = Directions(d: (0..<SPHERE_N).map { i in
        let z = 1 - 2 * (Double(i) + 0.5) / Double(SPHERE_N)
        let ph = Double(i) * Double.pi * (3 - 5.0.squareRoot())
        let s = (1 - z * z).squareRoot()
        return [s * cos(ph), s * sin(ph), z]
    }, w: [Double](repeating: 1.0 / Double(SPHERE_N), count: SPHERE_N))

    /// For the second order: sunlight scattered once comes, in the twilight, from a thin sunlit layer seen just over the
    /// horizon toward the Sun, which an even spread of directions mostly misses (with 36 even ones the sky 9-12 degrees
    /// down came out 2-5 times too dark). So the elevations crowd toward the horizon (their sines as the signed square of
    /// an even spread), the azimuths are even, and only the Sun's side of the x-z plane is gathered: the light is the same
    /// mirrored across it (each direction stands for both).
    private static let FINE: Directions = {
        var d: [[Double]] = [], w: [Double] = []
        func sinOf(_ u: Double) -> Double { (u > 0 ? 1 : u < 0 ? -1 : 0) * u * u }
        for i in 0..<FINE_ELEVATIONS {
            let t0 = -1 + 2.0 * Double(i) / Double(FINE_ELEVATIONS), t1 = -1 + 2.0 * Double(i + 1) / Double(FINE_ELEVATIONS), t = (t0 + t1) / 2
            let z = sinOf(t), band = (sinOf(t1) - sinOf(t0)) / 2   // this band's share of the sphere
            let s = (1 - z * z).squareRoot()
            for j in 0..<FINE_AZIMUTHS {
                let ph = Double.pi * (Double(j) + 0.5) / Double(FINE_AZIMUTHS)
                d.append([s * cos(ph), s * sin(ph), z])
                w.append(band / Double(FINE_AZIMUTHS))
            }
        }
        return Directions(d: d, w: w)
    }()

    /// wavelengths (nm)
    private static let L: [Double] = (0..<16).map { 400.0 + 20 * Double($0) }
    static let NL = 16
    /// the Sun's spectrum above the air (W m^-2 nm^-1, roughly as ASTM E-490, at 20 nm steps)
    private static let SOLAR: [Double] = [1.69, 1.75, 1.80, 2.05, 2.03, 1.92, 1.83, 1.86, 1.80, 1.77, 1.74, 1.67, 1.60, 1.51, 1.48, 1.42]
    /// the Moon's colour against the Sun's: reflectance ~ wavelength, scaled to keep the V band's (photopic) light
    private static let MOON_TINT: [Double] = {
        let t = (0..<NL).map { L[$0] / 550 }
        var a = 0.0, b = 0.0
        for l in 0..<NL { a += SOLAR[l] * CIE_Y[l]; b += SOLAR[l] * t[l] * CIE_Y[l] }
        return (0..<NL).map { t[$0] * a / b }
    }()
    /// ozone's absorption cross-section (cm^2): the Chappuis band, peaking at ~5e-21 near 600 nm, rounded
    private static let OZONE_XS: [Double] = [0.01e-21, 0.06e-21, 0.2e-21, 0.4e-21, 0.85e-21, 1.5e-21, 2.3e-21, 3.0e-21,
                                             3.9e-21, 4.6e-21, 5.1e-21, 4.6e-21, 3.4e-21, 2.3e-21, 1.7e-21, 1.2e-21]
    /// CIE 1931 2-degree colour matching functions
    private static let CIE_X: [Double] = [0.01431, 0.13438, 0.34828, 0.29080, 0.09564, 0.00490, 0.06327, 0.29040, 0.59450,
                                          0.91630, 1.06220, 0.85445, 0.44790, 0.16490, 0.04677, 0.01136]
    private static let CIE_Y: [Double] = [0.000396, 0.004, 0.023, 0.060, 0.13902, 0.323, 0.710, 0.954, 0.995, 0.870, 0.631,
                                          0.381, 0.175, 0.061, 0.017, 0.004102]
    private static let CIE_Z: [Double] = [0.06785, 0.6456, 1.74706, 1.6692, 0.81295, 0.272, 0.07825, 0.0203, 0.0039, 0.00165,
                                          0.0008, 0.00019, 0.00002, 0.0, 0.0, 0.0]
}
