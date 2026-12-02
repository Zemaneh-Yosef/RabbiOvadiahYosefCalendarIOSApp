import XCTest
@testable import ROYZmanimKit

/// The refraction physics: the 1D atmosphere, its ray tracer, Sweer's horizon, path media, terrain elevation.
final class PrimitivesTests: XCTestCase {
    let fx = Fixtures.json("astro-primitives.json")

    func testAtmosphere1D() {
        let heights = fx["heights"].doubles
        for c in fx["atmCases"].array {
            let a = c["args"]
            let atm = Atmosphere(temperatureC: a[0].d, pressureMb: a[1].d, heightM: a[2].d, vapourMb: a[3].d, latitudeDeg: a[4].dOpt ?? .nan)
            let what = "\(a.doubles)"
            assertClose(atm.T0, c["T0"].d, 1e-9, "atmosphere T/P", what)
            assertClose(atm.P0, c["P0"].d, 1e-9, "atmosphere T/P", what)
            for (k, h) in heights.enumerated() {
                assertClose(atm.nm1(h) * 1e6, c["nm1"][k].d * 1e6, 1e-9, "refractivity N (1e-6)", "\(what) h=\(h)")
                assertClose(atm.dndh(h) * 1e9, c["dndh"][k].d * 1e9, 1e-9, "dN/dh (1e-9/m)", "\(what) h=\(h)")
            }
            let R = c["R"].d
            for (k, (ho, aa)) in [(0.0, 0.0), (0, 0.5), (0, 5), (0, 45), (754, -0.5), (754, 0), (10, -0.05)].enumerated() {
                assertClose(rayRefraction(atm, ho, aa, R), c["refraction"][k].d, 1e-9, "1D refraction deg", "\(what) \(ho) \(aa)")
            }
            assertClose(rayRefraction(atm, -380, -0.2, R, 600, -420), c["refractionFloor"].d, 1e-9, "1D refraction deg", "\(what) basin")
            for (k, ho) in [0.0, 2, 100, 754, 3000].enumerated() {
                assertClose(seaHorizonAltitude(atm, ho, R), c["seaHorizon"][k].d, 1e-9, "sea horizon deg", "\(what) \(ho)")
            }
            let m = SphericalMedium(atm)
            for (k, (ho, tm, d)) in [(754.0, 900.0, 15000.0), (10, 0, 11000), (754, 1100, 60000)].enumerated() {
                assertClose(terrainElevation(m, ho, tm, d, R), c["terrain"][k].d, 1e-9, "terrain elevation deg", "\(what) \(ho) \(tm) \(d)")
            }
        }
    }

    func testSweerRadiusAndAir() {
        for c in fx["sweer"].array {
            let s = sweerHorizon(c["h"].d, c["g"].d, 6371000)
            assertClose(s.dipDeg, c["dipDeg"].d, 1e-10, "sweer", "dip \(c["h"].d)")
            assertClose(s.refractionRatio, c["refractionRatio"].d, 1e-10, "sweer", "ratio \(c["h"].d)")
        }
        for c in fx["radius"].array {
            let lat = c["lat"].d
            assertClose(earthRadiusAtLatitude(lat), c["r90"].d, 1e-9, "earth radius km", "\(lat)")
            assertClose(earthRadiusAtLatitude(lat, 30), c["r30"].d, 1e-9, "earth radius km", "\(lat) 30")
            assertClose(earthRadiusAtLatitude(lat, 0), c["r0"].d, 1e-9, "earth radius km", "\(lat) 0")
        }
        for c in fx["pressure"].array { assertClose(standardPressure(c["h"].d), c["p"].d, 1e-9, "air", "p \(c["h"].d)") }
        for c in fx["vapour"].array {
            assertClose(vapourPressureMb(c["t"].d, c["d"].dOpt, c["rh"].dOpt), c["e"].d, 1e-12, "air", "e \(c["t"].d)")
        }
        for c in fx["gravity"].array { assertClose(gravityAtLatitude(c["lat"].d), c["g"].d, 1e-12, "air", "g") }
        let g = fx["geometric"].doubles
        assertClose(geometricElevation(754, 900, 15000, 6371000), g[0], 1e-12, "terrain elevation deg", "geometric")
        assertClose(geometricElevation(0, 0, 11000, 6378000), g[1], 1e-12, "terrain elevation deg", "geometric")
        assertClose(geometricElevation(-400, 1000, 25000, 6372000), g[2], 1e-12, "terrain elevation deg", "geometric")
    }

    func testPathMedia() throws {
        for c in fx["paths"].array {
            let name = c["name"].s
            let o = c["options"]
            let profiles = try c["profiles"].decode([PathProfile].self)
            let m = PathMedium(profiles, surfaceLayer: o["surfaceLayer"].bOpt ?? true, humidity: o["humidity"].b,
                               latitudeDeg: o["latitudeDeg"].dOpt ?? .nan)
            let R = c["R"].d
            for (k, z) in [0.0, 0.3, 1, 2, 10, 60, 400, 2999, 3001, 20000].enumerated() {
                assertClose(m.nm1(z) * 1e6, c["nm1"][k].d * 1e6, 1e-9, "refractivity N (1e-6)", "\(name) z=\(z)")
                assertClose(m.dndh(z) * 1e9, c["dndh"][k].d * 1e9, 1e-8, "dN/dh (1e-9/m)", "\(name) z=\(z)")
            }
            for (k, (ho, a)) in [(2.0, 0.2), (2, 1), (2, 10), (100, -0.2), (400, 0), (2, -0.01), (800, -0.6)].enumerated() {
                assertClose(m.refraction(ho, a, R, 0), c["refraction"][k].d, 1e-8, "path refraction deg", "\(name) \(ho) \(a)")
            }
            for (k, ho) in [2.0, 10, 100, 800].enumerated() {
                assertClose(m.seaHorizon(ho, R, 0), c["seaHorizon"][k].d, 1e-8, "path sea horizon deg", "\(name) \(ho)")
            }
            for (k, (ho, a, d)) in [(2.0, 0.1, 20000.0), (100, -0.05, 40000), (800, -0.4, 60000), (2, 0.5, 3000)].enumerated() {
                let expected = c["heightAt"][k].isNull ? -Double.infinity : c["heightAt"][k].d
                let got = m.heightAt(ho, a, R, d, 0)!
                if expected == -.infinity { XCTAssertEqual(got, -.infinity, "\(name) heightAt \(k)") }
                else { assertClose(got, expected, 1e-6, "path ray height m", "\(name) \(ho) \(a) \(d)") }
            }
            for (k, (ho, tm, d)) in [(2.0, 300.0, 40000.0), (100, 10, 15000), (800, 1200, 90000), (2, 0, 30000)].enumerated() {
                assertClose(terrainElevation(m, ho, tm, d, R), c["terrain"][k].d, 1e-8, "terrain elevation deg", "\(name) \(ho) \(tm) \(d)")
            }
            for (k, (ho, tm, d)) in [(2.0, 300.0, 40000.0), (2, 0, 30000)].enumerated() {
                assertClose(terrainElevation(m, ho, tm, d, R, 0, .scan), c["terrainScan"][k].d, 1e-8, "terrain elevation deg", "\(name) scan")
                assertClose(terrainElevation(m, ho, tm, d, R, 0, .auto), c["terrainAuto"][k].d, 1e-8, "terrain elevation deg", "\(name) auto")
            }
            assertClose(m.maxCurvature(0, 400)! * 1e9, c["maxCurvature"].d * 1e9, 1e-6, "dN/dh (1e-9/m)", "\(name) maxCurvature")
            for (k, (ho, a)) in [(2.0, 0.0), (2, 0.1), (100, -0.1)].enumerated() {
                let e = c["trapLimit"][k]
                let got = m.trapLimit(ho, a, R)
                if e.isNull { XCTAssertNil(got, "\(name) trapLimit \(k)") } else { assertClose(got ?? .nan, e.d, 1e-9, "path refraction deg", "\(name) trap \(k)") }
            }
        }
    }
}
