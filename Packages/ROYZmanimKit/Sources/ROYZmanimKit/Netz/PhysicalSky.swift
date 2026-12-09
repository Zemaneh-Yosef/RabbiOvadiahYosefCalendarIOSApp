// PhysicalSky.swift — the sky's brightness and colour in any direction, and the sky as the Netz screen draws it (the
// Android app's classes/netz/PhysicalSky.kt, commit 19f412c).

import Foundation

/// The sky as drawn (`PhysicalSky.render`): an opaque colour per point of a cols x rows grid, to be stretched over the
/// screen; how bright the ground shows (0-1, 1: as its daylight imagery) and how much of its colour (1: all; less as the eye
/// turns to night vision).
public struct SkyImage: Sendable {
    public let cols: Int, rows: Int
    /// cols x rows pixels, 0xAARRGGBB (all opaque), rows top to bottom: the same layout as `Panorama.argb`.
    public let argb: [UInt32]
    /// the luminance (cd/m^2) the eye was taken as adapted to
    public let adaptCdM2: Double
    public let ground: Double
    public let groundColour: Double
}

/// The sky's brightness and colour in any direction, from the Sun's place (and the Moon's) and the air that day:
///
///  - The sunlit and moonlit sky: the light's spectrum worked out along each line of sight (`SkySpectrum`: scattering by
///    the air and the day's haze, once and many times, through the ozone layer, with the Earth's shadow), which gives both
///    its brightness (cd/m^2) and its colour: the blue of the day, the reds and the Earth's shadow of twilight, the blue
///    hour. The Moon's light is the Sun's, reflected (a little redder), as bright as its phase makes it (Allen's magnitudes).
///  - The night sky's own light (airglow, zodiacal light, starlight; with the solar cycle), brighter toward the horizon and
///    dimmed by the air: B. Schaefer's model (Sky & Telescope, May 1998), the one term of it kept. What dims it is the air's
///    extinction K (magnitudes per airmass, V band): Rayleigh scattering (less high up), ozone, water vapour (from the
///    temperature and humidity) and haze (from the aerosol optical depth).
///  - Light pollution (the server's World Atlas lookup, brought to this year) is added as warm (sodium / warm LED) light:
///    the zenith's, rising toward the horizon so that its mean over the sky is the server's sky average.
///  - Display: as the eye sees it, which turns from colour to night vision as the light fades (H. W. Jensen et al. 2000,
///    as Stellarium does); as a camera exposes (Reinhard's tone curve, the eye adapted to the view's average, never to less
///    than a dim twilight's, so the night stays dark); then sRGB.
///
/// sunAltDeg: the Sun's apparent altitude; sunAzDeg: its azimuth. elevationM: the observer's height above sea level.
/// lightPollutionBlp: the server's light pollution averaged over the sky (cd/m^2, HazeData.blpCdM2: its zenith value times
/// `lpSkyAverage`), nil if unknown. moon: where the Moon is and its phase, or nil to leave its light out.
///
/// The first sky for an air builds that air's tables (a fraction of a second on a phone); later ones reuse them.
public final class PhysicalSky: @unchecked Sendable {
    /// The Moon: where it is (apparent altitude, azimuth), its phase angle (0 full, 180 new) and its distance (km).
    public struct Moon: Hashable, Sendable {
        public var altDeg: Double, azDeg: Double, phaseAngleDeg: Double, distanceKm: Double
        public init(altDeg: Double, azDeg: Double, phaseAngleDeg: Double, distanceKm: Double = PhysicalSky.meanMoonKm) {
            self.altDeg = altDeg; self.azDeg = azDeg; self.phaseAngleDeg = phaseAngleDeg; self.distanceKm = distanceKm
        }

        /// its light above the air as a share of the Sun's (V band): Allen's magnitude by phase, at its distance
        public var shareOfSun: Double {
            let p = min(abs(phaseAngleDeg), 180)
            let v = -12.73 + 0.026 * p + 4e-9 * pow(p, 4) + 5 * log10(distanceKm / PhysicalSky.meanMoonKm)
            return pow(10, -0.4 * (v - PhysicalSky.sunV))
        }
    }

    public let air: SkyAir
    /// The air's extinction (magnitudes per airmass, V band).
    public let extinction: Double

    /// the light pollution's colour: the lamps' light as this air scatters it
    private let lpXy: (x: Double, y: Double)
    /// the light pollution's luminance at the zenith (cd/m^2)
    private let lp: Double
    private let sun: SIMD3<Double>
    private let sunZenith: Double
    private let nightTerm: Double
    private let moonDir: SIMD3<Double>?
    private let moonShare: Double
    private let moonAlt: Double

    private let spectrum: SkySpectrum

    public init(sunAltDeg: Double, sunAzDeg: Double, air: SkyAir, elevationM: Double, lightPollutionBlp: Double?, year: Int,
                moon: Moon? = nil) {
        self.air = air
        lpXy = SkySpectrum.skyglowXy(lampK: Self.lampK, aod: air.aod ?? SkyAir.aodTypical, angstrom: air.angstrom)
        lp = max(0, lightPollutionBlp ?? 0) / Self.lpSkyAverage
        sun = Self.unit(sunAltDeg, sunAzDeg)
        sunZenith = (90 - sunAltDeg) * DEG

        let h = max(0, elevationM)
        let aod = air.aod ?? SkyAir.aodTypical
        let t = air.temperatureC ?? Self.defaultTemperatureC
        let rh = air.relativeHumidity ?? Self.defaultHumidity
        // Rayleigh (by the pressure at the observer's height) and ozone, as StarNightfall's nightfall by the stars has them;
        // water vapour as Schaefer has it (more in warm, damp air); haze straight from its optical depth (1.0857 mag per unit)
        let rayleigh = Self.rayleighK * pow(1 - 0.0065 * h / 288.15, 5.25588)
        let water = 0.031 * 0.94 * (rh / 100) * exp(t / 15) * exp(-h / 8200)
        extinction = rayleigh + Self.ozoneK * air.ozone / SkyAir.typicalOzoneDu + water + Self.aodToMag * aod

        nightTerm = 1.0e-13 + 0.3e-13 * cos(0.57118 * Double(year - 1992))

        // rounded, so the tables built for an air are reused for the next second's sky
        func r(_ x: Double, _ step: Double) -> Double { roundHalfUp(x / step) * step }
        spectrum = SkySpectrum.of(SkySpectrum.Optics(
            aod: r(aod, 0.001), temperatureC: r(t, 1), elevationM: r(h, 10),
            hazeScaleM: r(air.hazeScaleHeightM, 50), angstrom: r(air.angstrom, 0.05), g: r(air.asymmetry, 0.01),
            albedoBlue: r(air.albedoBlue, 0.01), albedoRed: r(air.albedoRed, 0.01), ozoneDu: r(air.ozone, 5)))
        // the Moon's light counts once the twilight has faded enough for it to (it is ~1/400,000 of the Sun's), and while
        // it is up or just set (the air above still catches it)
        if let moon = moon, moon.altDeg > -5 && sunAltDeg < Self.moonFromSunAlt {
            moonDir = Self.unit(moon.altDeg, moon.azDeg)
            moonShare = moon.shareOfSun
        } else {
            moonDir = nil
            moonShare = 0
        }
        moonAlt = moon?.altDeg ?? -90
    }

    /// The sky's luminance (cd/m^2) toward altDeg / azDeg, light pollution included. Below the horizon: as far above it.
    public func luminance(altDeg: Double, azDeg: Double) -> Double { xyz(Self.unit(altDeg, azDeg)).y }

    /// All the sky's light toward p, as CIE XYZ (Y in cd/m^2).
    private func xyz(_ p: SIMD3<Double>) -> SIMD3<Double> {
        var c = spectrum.xyz(p, sun)
        if let m = moonDir { c += spectrum.xyz(p, moon: m, share: moonShare) }
        // the night sky's own light, dimmed by the air below it, brighter toward the horizon
        let cosZ = abs(p.z)
        let glow = (0.4 + 0.6 / (0.04 + 0.96 * cosZ * cosZ).squareRoot()) * nightTerm *
            pow(10, -0.4 * extinction * Self.airmass(cosZ)) / 1.11e-15 * Self.nanolambertCdM2
        Self.add(&c, Self.glowX, Self.glowY, glow)
        if lp > 0 { Self.add(&c, lpXy.x, lpXy.y, lp * Self.lightPollutionShape(cosZ)) }
        return c
    }

    /// The sunlight scattered toward altDeg / azDeg alone (no Moon, night glow or light pollution), as CIE XYZ: for tests.
    func sunlitXyz(altDeg: Double, azDeg: Double) -> SIMD3<Double> { spectrum.xyz(Self.unit(altDeg, azDeg), sun) }

    /// The chromaticity x, y and luminance Y (cd/m^2) toward altDeg / azDeg, before the eye's adaptation.
    public func xyY(altDeg: Double, azDeg: Double) -> (x: Double, y: Double, lum: Double) {
        let c = xyz(Self.unit(altDeg, azDeg))
        let s = c.x + c.y + c.z
        return s > 0 && c.y > 0 ? (c.x / s, c.y / s, c.y) : (Self.nightX, Self.nightY, 0)
    }

    /// Illuminance (lux) on level ground: the sky's light over the whole dome (a coarse sum) plus the Sun's own when it is
    /// up, dimmed by the air on its way down.
    public func groundIlluminance() -> Double {
        var e = 0.0
        let nAlt = 9, nAz = 16
        let dAlt = Double.pi / 2 / Double(nAlt)
        let dAz = 2 * Double.pi / Double(nAz)
        for i in 0..<nAlt {
            let alt = (Double(i) + 0.5) * dAlt
            let w = sin(alt) * cos(alt) * dAlt * dAz
            for j in 0..<nAz { e += luminance(altDeg: alt / DEG, azDeg: (Double(j) + 0.5) * dAz / DEG) * w }
        }
        let sunAlt = 90 - sunZenith / DEG
        if sunAlt > 0 { e += Self.solarLux * sin(sunAlt * DEG) * pow(10, -0.4 * extinction * Self.airmass(sin(sunAlt * DEG))) }
        if moonDir != nil && moonAlt > 0 {
            e += Self.solarLux * moonShare * sin(moonAlt * DEG) * pow(10, -0.4 * extinction * Self.airmass(sin(moonAlt * DEG)))
        }
        return e
    }

    /// The log-average of the sky's luminance (cd/m^2) over the eye's field around headingDeg (see `render`).
    private func fieldAverage(_ headingDeg: Double) -> Double {
        var logSum = 0.0, wSum = 0.0
        for i in 0..<7 {
            let alt = 1.0 + Double(i) * 9.5
            let w = cos(alt * DEG)
            for j in -6...6 { logSum += w * log(max(luminance(altDeg: alt, azDeg: headingDeg + Double(j) * 10.0), 1e-6)); wSum += w }
        }
        return exp(logSum / wSum)
    }

    /// The sky over a screen widthPx x heightPx seen as the panorama sees it (pinhole: headingDeg at the centre column,
    /// centreAltDeg at y = horizonFraction * height, fovDeg across), sampled on a cols x rows grid to be stretched over it.
    /// Points below the horizon get the sky as far above it (the terrain covers them, or the sea reflects it).
    public func render(cols: Int, rows: Int, widthPx width: Int, heightPx height: Int, headingDeg: Double, centreAltDeg: Double,
                       horizonFraction: Double, fovDeg hFovDeg: Double) -> SkyImage {
        let f = (Double(width) / 2) / tan(hFovDeg / 2 * DEG)
        let cy = horizonFraction * Double(height) + f * tan(centreAltDeg * DEG)
        let n = cols * rows
        var xyy = [(x: Double, y: Double, lum: Double)](repeating: (0, 0, 0), count: n)
        // the rows shared out among the device's cores
        xyy.withUnsafeMutableBufferPointer { buf in
            let out = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: rows) { r in
                let y = (Double(r) + 0.5) * Double(height) / Double(rows)
                for c in 0..<cols {
                    let x = (Double(c) + 0.5) * Double(width) / Double(cols)
                    let daz = atan((x - Double(width) / 2) / f)
                    let alt = atan((cy - y) * cos(daz) / f) / DEG
                    out[r * cols + c] = xyY(altDeg: alt, azDeg: headingDeg + daz / DEG)
                }
            }
        }
        // the eye adapts to what is around it standing there, not to the screen's crop of it: the sky over a wide field
        // around the heading (from the horizon to 60 degrees up, 60 degrees to each side), so a view zoomed in on the glow
        // over the Sun shows it as dazzling as it is, not as the mid grey of a view that is all glow
        let adapt = max(Self.minAdaptCdM2, fieldAverage(headingDeg))
        // and to where it looks: each point is seen adapted half to that field and half to its own surroundings (about
        // `localDeg` around it), so a bright glow over the Sun doesn't darken the blue sky above it to grey
        let logA = log(adapt)
        var local = xyy.map { log(max($0.lum, Self.minAdaptCdM2)) }
        let cellsPerDeg = f * DEG / (Double(width) / Double(cols))
        Self.blur(&local, cols, rows, min(cols, max(1, Int(roundHalfUp(Self.localDeg * cellsPerDeg)))),
                  min(rows, max(1, Int(roundHalfUp(Self.localDeg * cellsPerDeg * Double(rows) / Double(cols) * Double(width) / Double(height))))))
        // how dark the scene is drawn at night: one factor for the whole view, from the field's adaptation (as Ward 1994),
        // so the bright twilight glow isn't drawn whiter than the sky around it; the local adaptation still drives the tone
        // curve and the Hunt effect
        let scale = Self.nightScale(adapt)
        var argb = [UInt32](repeating: 0, count: n)
        for i in 0..<n {
            let a = max(Self.minAdaptCdM2, exp((1 - Self.localAdapt) * logA + Self.localAdapt * local[i]))
            argb[i] = Self.display(x: xyy[i].x, y: xyy[i].y, lum: xyy[i].lum, adaptCdM2: a, scale: scale)
        }
        // the ground as the eye sees it: adapted to the whole sky's light (not to the bright glow in view, as a camera would,
        // which leaves the land a silhouette all twilight): about as in daylight through civil twilight, then fading, and at
        // night dimmed with the sky by the same scale (1 by day)
        let white = groundIlluminance() / .pi // a white surface's luminance
        let adaptGround = max(Self.minAdaptCdM2, white)
        let ground = max(Self.minGround, min(1, scale * Self.toneOf(lum: Self.perceived(white), adaptCdM2: adaptGround) / Self.toneOf(lum: adaptGround, adaptCdM2: adaptGround)))
        return SkyImage(cols: cols, rows: rows, argb: argb, adaptCdM2: adapt, ground: ground, groundColour: Self.photopic(white))
    }

    // MARK: - Constants and the display

    /// how much of the eye's adaptation is to a point's surroundings rather than to the whole view
    private static let localAdapt = 0.5
    /// the surroundings a point's local adaptation is to (degrees each way)
    private static let localDeg = 10.0

    /// A box blur of a cols x rows grid, rx and ry cells each way, twice (about a Gaussian); edges held.
    private static func blur(_ v: inout [Double], _ cols: Int, _ rows: Int, _ rx: Int, _ ry: Int) {
        var t = [Double](repeating: 0, count: v.count)
        for _ in 0..<2 {
            for r in 0..<rows {
                for c in 0..<cols {
                    var s = 0.0
                    for k in -rx...rx { s += v[r * cols + max(0, min(cols - 1, c + k))] }
                    t[r * cols + c] = s / Double(2 * rx + 1)
                }
            }
            for r in 0..<rows {
                for c in 0..<cols {
                    var s = 0.0
                    for k in -ry...ry { s += t[max(0, min(rows - 1, r + k)) * cols + c] }
                    v[r * cols + c] = s / Double(2 * ry + 1)
                }
            }
        }
    }

    private static let rayleighK = 0.1066
    private static let ozoneK = 0.031
    private static let aodToMag = 1.0857
    /// night vision's colour (xy), and the colour where there is no light at all
    private static let nightX = 0.25
    private static let nightY = 0.25
    /// Schaefer's (and Stellarium's) standard air, when the weather is unknown
    public static let defaultTemperatureC = 15.0
    public static let defaultHumidity = 40.0
    private static let nanolambertCdM2 = 3.183e-6
    /// the Sun's illuminance above the air at its mean distance (lux)
    private static let solarLux = 1.275e5
    /// the night sky's own glow: about white (airglow's green line and the stars' yellow)
    private static let glowX = 0.31
    private static let glowY = 0.33
    /// the Sun's V magnitude, the Moon's mean distance (km)
    private static let sunV = -26.74
    public static let meanMoonKm = 384_400.0
    /// the Sun's altitude below which the Moon's light is worked out (above it, it is lost in the twilight's)
    private static let moonFromSunAlt = -3.0
    /// the lamps' colour temperature (K): between the 3000 K LED street lights New York and many cities use and the 4000 K
    /// ones that are as common (and the last sodium lamps' warmer light)
    private static let lampK = 3_500.0
    /// the server's sky average of light pollution over its zenith value (its skyAverageFactor)
    public static let lpSkyAverage = 2.25
    /// The light pollution's rise toward the horizon (1 at the zenith; the longer path through the lit air near the
    /// ground), shaped as the night glow's; scaled so that its mean over the sky is `lpSkyAverage` (the mean of
    /// 1 / sqrt(0.04 + 0.96 cos^2 z) over the hemisphere is asinh(sqrt(0.96) / 0.2) / sqrt(0.96)).
    private static let lpRise = (lpSkyAverage - 1) / (asinh(0.96.squareRoot() / 0.2) / 0.96.squareRoot() - 1)
    static func lightPollutionShape(_ cosZ: Double) -> Double { 1 + lpRise * (1 / (0.04 + 0.96 * cosZ * cosZ).squareRoot() - 1) }
    /// The tone curve (Reinhard et al. 2002, as a camera exposes): a luminance `key` times the view's log-average shows as
    /// mid grey, brighter ones roll off toward white.
    private static let key = 0.5
    /// the least adaptation (cd/m^2): below a natural night sky's, only a guard against dividing by nothing. Night's
    /// darkness comes from `nightScale`; a floor of 0.1 held every view past about 8 degrees down as bright as nautical
    /// twilight.
    public static let minAdaptCdM2 = 1e-4
    /// the least the ground is shown (the old night table's 0.16), so the ridge stays readable at night
    public static let minGround = 0.16

    private static func airmass(_ cosZ: Double) -> Double { 1 / (cosZ + 0.025 * exp(-11 * cosZ)) }

    private static func unit(_ altDeg: Double, _ azDeg: Double) -> SIMD3<Double> {
        let a = altDeg * DEG, z = azDeg * DEG
        return SIMD3(cos(a) * sin(z), cos(a) * cos(z), sin(a))
    }

    /// adds light of chromaticity x, y and luminance lum to XYZ c
    private static func add(_ c: inout SIMD3<Double>, _ x: Double, _ y: Double, _ lum: Double) {
        c.x += x / y * lum; c.y += lum; c.z += (1 - x - y) / y * lum
    }

    /// The tone curve's level (0-1) of a luminance, the eye adapted to a view averaging adaptCdM2.
    public static func toneOf(lum lumCdM2: Double, adaptCdM2: Double) -> Double {
        let l = key * max(0, lumCdM2) / adaptCdM2
        return l / (1 + l)
    }

    /// How much dimmer a dark scene shows than the tone curve alone would draw it (1 from `nightFromCdM2` up). The tone
    /// curve shows any view's average as mid grey, so a night sky lit by a city's glow (~0.1 cd/m^2) would look like the
    /// twilight's; the eye adapted to it sees it as dark. Below it, the scene keeps its brightness relative to a twilit one
    /// as G. Ward's visibility-matching scale has it (Graphics Gems IV, 1994: the display luminance that matches what the eye
    /// can make out, for a screen adapted to `displayAdaptCdM2`).
    public static func nightScale(_ adaptCdM2: Double) -> Double {
        adaptCdM2 >= nightFromCdM2 ? 1 : ward(adaptCdM2) / ward(nightFromCdM2)
    }

    /// Ward's scale times the adaptation: what the view's average shows as, in the screen's light
    private static func ward(_ la: Double) -> Double { la * pow((1.219 + pow(displayAdaptCdM2, 0.4)) / (1.219 + pow(la, 0.4)), 2.5) }
    /// the scene's average (cd/m^2) below which it is drawn dimmer: about where colour vision starts to fade
    private static let nightFromCdM2 = 3.0
    /// a phone screen's mid level (cd/m^2): half of ~100
    private static let displayAdaptCdM2 = 50.0

    /// The light as the eye feels it: below ~4 cd/m^2 the rods take over, and see less (Jensen et al. 2000).
    public static func perceived(_ lum: Double) -> Double { let s = photopic(lum); return 0.4468 * (1 - s) * lum + s * lum }

    /// 1 above ~4 cd/m^2 (colour vision), 0 below 0.01 (night vision), smoothly between.
    private static func photopic(_ lum: Double) -> Double {
        if lum <= 0.01 { return 0 }
        if lum > 3.981 { return 1 }
        let o = (log10(lum) + 2) / 2.6
        return o * o * (3 - 2 * o)
    }

    /// A colour as the eye sees it, as opaque sRGB (0xAARRGGBB): in dim light the rods take over and colours fade to night
    /// blue (xy 0.25, 0.25) and the light looks dimmer (Jensen et al. 2000: full colour above ~4 cd/m^2, none below 0.01),
    /// then the tone curve. scale: `nightScale` of the whole view's adaptation (by default of adaptCdM2 itself).
    public static func display(x x0: Double, y y0: Double, lum: Double, adaptCdM2: Double, scale: Double? = nil) -> UInt32 {
        let s = photopic(lum)
        let x = nightX + (x0 - nightX) * s
        let y = nightY + (y0 - nightY) * s
        // the scene's light as the eye feels it, scaled so that the view's average is `key`
        let l0 = key * perceived(lum) * (scale ?? nightScale(adaptCdM2)) / adaptCdM2
        // (no chromatic adaptation: the sky is both the light and what is looked at, and adapting to its colour, as
        // CIECAM02 does to the light on a white page, would turn the blue of dawn grey)
        // the tone curve applied to each cone's signal (iCAM06, Kuang, Johnson & Fairchild 2007), not to the luminance:
        // light far above the eye's adaptation saturates all three cones and looks whiter (the glow by the Sun white-gold,
        // not orange), while mid tones, as the blue sky, keep their colour. The cones' responses (Hunt-Pointer-Estevez) are
        // scaled so that the screen's white gives equal ones, so greys stay grey at every level.
        var lms = mul(hpe, SIMD3(x / y * l0, l0, (1 - x - y) / y * l0))
        for k in 0..<3 { let v = max(0, lms[k] / hpeD65[k]); lms[k] = v / (1 + v) * hpeD65[k] }
        let xyz = mul(hpeInv, lms)
        // and, as iCAM06 then does, the Hunt effect: colours look more colourful in brighter light (its chroma scale in the
        // IPT space, for the luminance the eye is adapted to)
        var ipt = toIpt(xyz)
        let c = (ipt[1] * ipt[1] + ipt[2] * ipt[2]).squareRoot()
        if c > 0 {
            let la = max(0, adaptCdM2)
            let k = 1 / (5 * la + 1)
            let k4 = k * k * k * k
            let fl = 0.2 * k4 * 5 * la + 0.1 * (1 - k4) * (1 - k4) * cbrt(5 * la)
            let hunt = pow(fl + 1, 0.15) * (1.29 * c * c - 0.27 * c + 0.42) / (c * c - 0.31 * c + 0.42)
            ipt[1] *= hunt; ipt[2] *= hunt
        }
        let back = fromIpt(ipt)
        let X = back[0], Y = back[1], Z = back[2]
        var r = 3.2406 * X - 1.5372 * Y - 0.4986 * Z
        var g = -0.9689 * X + 1.8758 * Y + 0.0415 * Z
        var b = 0.0557 * X - 0.2040 * Y + 1.0570 * Z
        // a colour outside what the screen shows is brought in toward the grey of its own brightness (not clipped, which
        // would turn the warm glow over the Sun pure yellow)
        let m = min(r, min(g, b))
        if m < 0 && Y > 0 {
            let k = Y / (Y - m)
            r = Y + (r - Y) * k; g = Y + (g - Y) * k; b = Y + (b - Y) * k
        }
        return 0xff00_0000 | srgb(r) << 16 | srgb(g) << 8 | srgb(b)
    }

    private static func mul(_ m: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(m[0] * v[0] + m[1] * v[1] + m[2] * v[2], m[3] * v[0] + m[4] * v[1] + m[5] * v[2], m[6] * v[0] + m[7] * v[1] + m[8] * v[2])
    }
    private static let d65 = SIMD3(0.95047, 1.0, 1.08883)
    private static let hpe: [Double] = [0.38971, 0.68898, -0.07868, -0.22981, 1.18340, 0.04641, 0.0, 0.0, 1.0]
    private static let hpeInv: [Double] = [1.910197, -1.112124, 0.201908, 0.370950, 0.629054, -0.000008, 0.0, 0.0, 1.0]
    private static let hpeD65 = mul(hpe, d65)

    /// CIE XYZ (D65, white Y = 1) to IPT (Ebner & Fairchild 1998) and back.
    private static func toIpt(_ xyz: SIMD3<Double>) -> SIMD3<Double> {
        var l = mul(iptLms, xyz)
        for k in 0..<3 { l[k] = l[k] >= 0 ? pow(l[k], 0.43) : -pow(-l[k], 0.43) }
        return mul(iptFwd, l)
    }

    private static func fromIpt(_ ipt: SIMD3<Double>) -> SIMD3<Double> {
        var l = mul(iptBack, ipt)
        for k in 0..<3 { l[k] = l[k] >= 0 ? pow(l[k], 1 / 0.43) : -pow(-l[k], 1 / 0.43) }
        return mul(iptLmsInv, l)
    }

    private static let iptLms: [Double] = [0.4002, 0.7075, -0.0807, -0.2280, 1.1500, 0.0612, 0.0, 0.0, 0.9184]
    private static let iptLmsInv: [Double] = [1.8502, -1.1383, 0.2385, 0.3668, 0.6439, -0.0107, 0.0, 0.0, 1.0889]
    private static let iptFwd: [Double] = [0.4, 0.4, 0.2, 4.455, -4.851, 0.396, 0.8056, 0.3572, -1.1628]
    private static let iptBack: [Double] = [1.0, 0.0976, 0.2052, 1.0, -0.1139, 0.1332, 1.0, 0.0326, -0.6769]

    private static func srgb(_ c: Double) -> UInt32 {
        let l = max(0, min(1, c))
        let v = l < 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1 / 2.4) - 0.055
        return UInt32(max(0, min(255, roundHalfUp(v * 255))))
    }
}
