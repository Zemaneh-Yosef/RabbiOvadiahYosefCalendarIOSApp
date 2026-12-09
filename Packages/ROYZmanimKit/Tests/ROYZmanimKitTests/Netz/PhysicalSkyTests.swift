import XCTest
@testable import ROYZmanimKit

/// The physical sky against what is measured, and how it answers the air (the Android app's PhysicalSkyTest, commit
/// 19f412c). The Sun is in the east (azimuth 90).
final class PhysicalSkyTests: XCTestCase {
    private func sky(_ sunAlt: Double, _ air: SkyAir = .typical, lp: Double? = nil) -> PhysicalSky {
        PhysicalSky(sunAltDeg: sunAlt, sunAzDeg: 90, air: air, elevationM: 0, lightPollutionBlp: lp, year: 2026)
    }
    private let clean = SkyAir(aod: 0.03, relativeHumidity: 30, temperatureC: 0)
    private let hazy = SkyAir(aod: 0.8, relativeHumidity: 60, temperatureC: 30)

    private func render(_ s: PhysicalSky, _ cols: Int, _ rows: Int, _ w: Int, _ h: Int) -> SkyImage {
        s.render(cols: cols, rows: rows, widthPx: w, heightPx: h, headingDeg: 90, centreAltDeg: 0, horizonFraction: 0.82, fovDeg: 14)
    }

    func testBrightnessAsMeasured() {
        // a clear day's zenith: a few thousand cd/m^2
        XCTAssertTrue((1_000...10_000).contains(sky(30).luminance(altDeg: 90, azDeg: 0)))
        // on level ground: ~3 lux at the end of civil twilight, ~0.01 at the end of nautical, ~0.001 on a moonless night
        XCTAssertTrue((1...20).contains(sky(-6).groundIlluminance()))
        XCTAssertTrue((0.003...0.05).contains(sky(-12).groundIlluminance()))
        XCTAssertTrue((0.0002...0.003).contains(sky(-18).groundIlluminance()))
        // brighter toward the Sun, and darker as it sinks, down to the night sky's own glow
        XCTAssertGreaterThan(sky(-4).luminance(altDeg: 5, azDeg: 90), 4 * sky(-4).luminance(altDeg: 5, azDeg: 270))
        var last = Double.greatestFiniteMagnitude
        for a in stride(from: 30, through: -18, by: -1) {
            let l = sky(Double(a)).luminance(altDeg: 30, azDeg: 0)
            XCTAssertLessThanOrEqual(l, last * (1 + 1e-9), "at \(a): \(l) after \(last)")
            last = l
        }
    }

    func testTheAirChangesTheSky() {
        // more haze, more water vapour, more extinction
        XCTAssertTrue(sky(10, clean).extinction < sky(10).extinction && sky(10).extinction < sky(10, hazy).extinction)
        XCTAssertGreaterThan(sky(10, SkyAir(aod: 0.15, relativeHumidity: 90, temperatureC: 30)).extinction,
                             sky(10, SkyAir(aod: 0.15, relativeHumidity: 20, temperatureC: -10)).extinction)
        // clean air: a deeper blue overhead; haze: whiter
        func blueness(_ v: (x: Double, y: Double, lum: Double)) -> Double { 1 - v.x - v.y }
        let zClean = sky(30, clean).xyY(altDeg: 90, azDeg: 0)
        let zTyp = sky(30).xyY(altDeg: 90, azDeg: 0)
        let zHazy = sky(30, hazy).xyY(altDeg: 90, azDeg: 0)
        XCTAssertTrue(blueness(zClean) > blueness(zTyp) && blueness(zTyp) > blueness(zHazy))
        XCTAssertTrue(zTyp.x < 0.29 && zTyp.y < 0.30)
    }

    func testTwilightColours() {
        // at sunrise the horizon under the Sun is orange-red, the sky overhead blue
        let s = sky(0)
        XCTAssertGreaterThan(s.xyY(altDeg: 2, azDeg: 90).x, 0.45)
        XCTAssertLessThan(s.xyY(altDeg: 90, azDeg: 0).x, 0.29)
        // the blue hour: the zenith stays blue with the Sun well down
        XCTAssertLessThan(sky(-4).xyY(altDeg: 90, azDeg: 0).x, 0.28)
        // where the Sun no longer reaches, the light scattered many times keeps the zenith a deep blue (~25,000 K and more)
        let deep = sky(-8).xyY(altDeg: 90, azDeg: 0)
        XCTAssertTrue(deep.x < 0.24 && deep.y < 0.24)
    }

    func testLightPollution() {
        let dark = sky(-18)
        let city = sky(-18, lp: 0.03)
        // the server's value is the sky's average: the zenith has 1 / 2.25 of it, the horizon more, the mean over the sky all
        XCTAssertEqual(dark.luminance(altDeg: 90, azDeg: 0) + 0.03 / PhysicalSky.lpSkyAverage, city.luminance(altDeg: 90, azDeg: 0), accuracy: 1e-9)
        XCTAssertGreaterThan(city.luminance(altDeg: 5, azDeg: 0) - dark.luminance(altDeg: 5, azDeg: 0), 3 * 0.03 / PhysicalSky.lpSkyAverage)
        let n = 2000
        var mean = 0.0
        for i in 0..<n { mean += PhysicalSky.lightPollutionShape((Double(i) + 0.5) / Double(n)) / Double(n) } // even in cos z: even in solid angle
        XCTAssertEqual(PhysicalSky.lpSkyAverage, mean, accuracy: 1e-3)
        XCTAssertGreaterThan(city.groundIlluminance(), 10 * dark.groundIlluminance())
        // warm light: the night sky's colour moves toward orange
        XCTAssertGreaterThan(city.xyY(altDeg: 45, azDeg: 0).x, dark.xyY(altDeg: 45, azDeg: 0).x)
    }

    func testTheScreenDarkensThroughTheNight() {
        // as drawn: a dark night stays dark, and a light-polluted one never brightens as the twilight ends
        for lp in [nil, 0.03] {
            var last = 2.0
            for a in stride(from: -2, through: -18, by: -1) {
                let im = render(sky(Double(a), lp: lp), 24, 42, 400, 700)
                XCTAssertLessThanOrEqual(im.ground, last + 1e-3, "ground at \(a) with \(String(describing: lp))")
                last = im.ground
            }
        }
        let night = render(sky(-18), 8, 8, 400, 400)
        let top = night.argb[0]
        XCTAssertTrue((top >> 16 & 0xff) < 20 && (top >> 8 & 0xff) < 20 && (top & 0xff) < 30)
        // daylight and civil twilight: the ground shown about as it is; by the end of nautical twilight, dim and colourless
        XCTAssertEqual(render(sky(30), 8, 8, 400, 400).ground, 1, accuracy: 0.05)
        XCTAssertGreaterThan(render(sky(-5), 8, 8, 400, 400).ground, 0.8)
        let nautical = render(sky(-12), 8, 8, 400, 400)
        XCTAssertTrue(nautical.ground < 0.3 && nautical.groundColour < 0.1)
    }

    func testMoonlight() {
        // a full Moon 45 degrees up on a dark night: ~0.1-0.3 lux on the ground, the sky ~100 times brighter than moonless
        let moon = PhysicalSky.Moon(altDeg: 45, azDeg: 270, phaseAngleDeg: 0)
        let lit = PhysicalSky(sunAltDeg: -25, sunAzDeg: 90, air: .typical, elevationM: 0, lightPollutionBlp: nil, year: 2026, moon: moon)
        let dark = sky(-25)
        XCTAssertTrue((0.08...0.4).contains(lit.groundIlluminance()))
        XCTAssertGreaterThan(lit.luminance(altDeg: 60, azDeg: 0), 10 * dark.luminance(altDeg: 60, azDeg: 0))
        // a crescent's light is far less, and the Moon's light counts for nothing in daylight
        let crescent = PhysicalSky(sunAltDeg: -25, sunAzDeg: 90, air: .typical, elevationM: 0, lightPollutionBlp: nil, year: 2026,
                                   moon: PhysicalSky.Moon(altDeg: 45, azDeg: 270, phaseAngleDeg: 140))
        XCTAssertLessThan(crescent.groundIlluminance(), lit.groundIlluminance() / 10)
        XCTAssertEqual(sky(20).luminance(altDeg: 60, azDeg: 0),
                       PhysicalSky(sunAltDeg: 20, sunAzDeg: 90, air: .typical, elevationM: 0, lightPollutionBlp: nil, year: 2026, moon: moon)
                        .luminance(altDeg: 60, azDeg: 0), accuracy: 1e-9)
    }

    func testDustYellowsTheSky() {
        let dusty = sky(30, SkyAir.of(aod: 0.5, spec: nil, haze: .init(depthM: 2000, fineShare: 0.15, dustShare: 0.85, seaSaltShare: 0)))
        let smoky = sky(30, SkyAir.of(aod: 0.5, spec: nil, haze: .init(depthM: 2000, fineShare: 0.9, dustShare: 0, seaSaltShare: 0)))
        // overhead: dust takes out blue there. (Away from the Sun it need not: dust scatters more strongly forward than smoke,
        // so less of its light goes that way, and the sky there keeps more of the molecules' blue.)
        let d = dusty.xyY(altDeg: 90, azDeg: 0)
        let f = smoky.xyY(altDeg: 90, azDeg: 0)
        XCTAssertGreaterThan(d.x + d.y, f.x + f.y, "dust \(d) smoke \(f)")
    }

    func testDisplayKeepsGreyGreyAndWhitensBrightWarmLight() {
        func rgb(_ c: UInt32) -> [Int] { [Int(c >> 16 & 0xff), Int(c >> 8 & 0xff), Int(c & 0xff)] }
        // daylight's white (D65) stays grey at every level
        for lum in [100.0, 1_000, 10_000] {
            let c = rgb(PhysicalSky.display(x: 0.3127, y: 0.3290, lum: lum, adaptCdM2: 1_000))
            XCTAssertLessThanOrEqual(c.max()! - c.min()!, 3, "grey at \(lum): \(c)")
        }
        // the warm glow by a low Sun: the brighter, the less saturated (the cones saturate)
        func sat(_ lum: Double) -> Double {
            let c = rgb(PhysicalSky.display(x: 0.41, y: 0.40, lum: lum, adaptCdM2: 1_000))
            return Double(c.max()! - c.min()!) / Double(c.max()!)
        }
        XCTAssertLessThan(sat(20_000), sat(1_000), "glow \(sat(1_000)) vs \(sat(20_000))")
        // the blue sky at the view's average stays blue
        let skyC = rgb(PhysicalSky.display(x: 0.26, y: 0.275, lum: 1_000, adaptCdM2: 1_000))
        XCTAssertGreaterThan(skyC[2] - skyC[0], 30, "sky \(skyC)")
    }

    /// The grid the Netz screen draws (24 columns, a phone's shape), timed once the air's tables are built.
    func testRenderTiming() {
        let air = SkyAir(aod: 0.2, relativeHumidity: 50, temperatureC: 12)
        let moon = PhysicalSky.Moon(altDeg: 20, azDeg: 200, phaseAngleDeg: 60)
        var t = Date()
        let s = PhysicalSky(sunAltDeg: -3, sunAzDeg: 95, air: air, elevationM: 30, lightPollutionBlp: 0.01, year: 2026, moon: moon)
        let tables = Date().timeIntervalSince(t)
        t = Date()
        let im = s.render(cols: 24, rows: 52, widthPx: 1179, heightPx: 2556, headingDeg: 95, centreAltDeg: 0, horizonFraction: 0.82, fovDeg: 30)
        let frame = Date().timeIntervalSince(t)
        XCTAssertEqual(im.argb.count, 24 * 52)
        XCTAssertTrue(im.argb.allSatisfy { $0 >> 24 == 0xff })
        print(String(format: "PhysicalSky: tables %.0f ms, 24 x 52 frame %.0f ms", tables * 1000, frame * 1000))
    }
}
