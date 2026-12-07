import XCTest
@testable import ROYZmanimKit

/// The day's air for the drawn sky and the distance haze (the Android app's SkyAirTest, commit efee2b7).
final class SkyAirTests: XCTestCase {
    private func r(_ c: UInt32) -> Int { Int(c >> 16 & 0xff) }
    private func g(_ c: UInt32) -> Int { Int(c >> 8 & 0xff) }
    private func b(_ c: UInt32) -> Int { Int(c & 0xff) }
    /// max - min channel: how coloured
    private func chroma(_ c: UInt32) -> Int { max(r(c), g(c), b(c)) - min(r(c), g(c), b(c)) }

    func testTypicalAirIsTheOldHaze() {
        let t = SkyAir.typical
        XCTAssertEqual(t.hazeScaleM, 45_000, accuracy: 1e-9)
        XCTAssertEqual(t.hazeMax, 0.75, accuracy: 1e-12)
        XCTAssertEqual(t.hazeColour, 0xffc4ccd6)
        XCTAssertEqual(SkyAir(aod: SkyAir.aodTypical, relativeHumidity: 20).haziness, 0, accuracy: 1e-12)
    }

    func testVisibilityFollowsTheHaze() {
        XCTAssertEqual(SkyAir.typical.visibilityKm, 35, accuracy: 1)
        let clean = SkyAir(aod: 0.03, relativeHumidity: 30)
        let hazy = SkyAir(aod: 0.8, relativeHumidity: 30)
        XCTAssertGreaterThan(clean.visibilityKm, 100)
        XCTAssertLessThan(hazy.visibilityKm, 8)
        XCTAssertTrue(clean.hazeScaleM > 100_000 && hazy.hazeScaleM < 15_000)
        XCTAssertTrue(clean.hazeMax < 0.75 && hazy.hazeMax > 0.75)
        XCTAssertEqual(SkyAir(aod: 0.01).haziness, -1, accuracy: 0)
        XCTAssertEqual(SkyAir(aod: 5).haziness, 1, accuracy: 0)
        // clean air's haze is bluer; dry haze browner than damp haze, which is whiter
        let c = clean.hazeColour
        XCTAssertGreaterThan(b(c) - r(c), 0xd6 - 0xc4)
        let dry = SkyAir(aod: 0.8, relativeHumidity: 20).hazeColour
        let wet = SkyAir(aod: 0.8, relativeHumidity: 95).hazeColour
        XCTAssertGreaterThan(r(dry), b(dry))
        XCTAssertLessThan(chroma(wet), chroma(dry))
    }

    func testHumidityFromTheWeather() {
        XCTAssertEqual(SkyAir.humidityOf(.surface(temperatureC: 10, relativeHumidity: 55))!, 55, accuracy: 0)
        // 20 C with a 10 C dew point is ~53%
        XCTAssertEqual(SkyAir.humidityOf(.surface(temperatureC: 20, dewPointC: 10))!, 52.6, accuracy: 0.5)
        XCTAssertNil(SkyAir.humidityOf(.surface(temperatureC: 20)))
        let path = AtmosphereSpec.path([PathProfile(distanceKm: 0, levels: [ProfileLevel(h: 900, t: 5, p: 900, rh: 40),
                                                                             ProfileLevel(h: 30, t: 12, p: 1010, rh: 80)])])
        XCTAssertEqual(SkyAir.humidityOf(path)!, 80, accuracy: 0)
        let air = SkyAir.of(aod: 0.1234, spec: .surface(temperatureC: 20, dewPointC: 10))
        XCTAssertEqual(air.relativeHumidity!, 55, accuracy: 0)
        XCTAssertEqual(air.aod!, 0.1234, accuracy: 0.004)
        XCTAssertEqual(air.temperatureC!, 20, accuracy: 0)
        XCTAssertEqual(SkyAir.temperatureOf(path)!, 12, accuracy: 0)
        // rounding keeps nearby values equal (the panorama is keyed by them)
        XCTAssertEqual(SkyAir.of(aod: 0.1234, spec: nil), SkyAir.of(aod: 0.1236, spec: nil))
    }

    func testOzoneByPlaceAndSeason() {
        // ~235 DU at the equator; at mid-latitudes most in spring (Jerusalem: ~320 in April, ~285 in December)
        XCTAssertEqual(SkyAir.ozoneClimatologyDu(lat: 0, lon: 35, dayOfYear: 100), 235, accuracy: 1)
        let april = SkyAir.ozoneClimatologyDu(lat: 31.8, lon: 35.2, dayOfYear: 100)
        let december = SkyAir.ozoneClimatologyDu(lat: 31.8, lon: 35.2, dayOfYear: 340)
        XCTAssertTrue((300...340).contains(april) && (270...300).contains(december) && april > december)
        // the southern spring is in September-October
        XCTAssertGreaterThan(SkyAir.ozoneClimatologyDu(lat: -35, lon: 150, dayOfYear: 280), SkyAir.ozoneClimatologyDu(lat: -35, lon: 150, dayOfYear: 100))
    }

    func testWhatTheHazeIs() {
        // coarse dust: a small Angstrom exponent, blue absorbed more than red; fine smoke / city haze: a large one
        let dust = SkyAir.of(aod: 0.4, spec: nil, haze: .init(depthM: nil, fineShare: 0.2, dustShare: 0.8, seaSaltShare: 0))
        let fine = SkyAir.of(aod: 0.4, spec: nil, haze: .init(depthM: nil, fineShare: 0.9, dustShare: 0, seaSaltShare: 0))
        XCTAssertTrue(dust.angstrom < 0.7 && fine.angstrom > 1.7)
        XCTAssertTrue(dust.albedoBlue < dust.albedoRed && dust.asymmetry > fine.asymmetry)
        // unknown make-up: the typical haze as before
        XCTAssertEqual(SkyAir.typical.angstrom, SkyAir.typicalAngstrom, accuracy: 0)
        XCTAssertEqual(SkyAir.typical.hazeScaleHeightM, SkyAir.typicalHazeHeightM, accuracy: 0)
        // the same haze in a shallower layer is denser near the ground: worse visibility
        let shallow = SkyAir.of(aod: 0.2, spec: nil, haze: .init(depthM: 800, fineShare: nil, dustShare: nil, seaSaltShare: nil))
        let deep = SkyAir.of(aod: 0.2, spec: nil, haze: .init(depthM: 3000, fineShare: nil, dustShare: nil, seaSaltShare: nil))
        XCTAssertLessThan(shallow.visibilityKm, deep.visibilityKm)
    }

    func testTheHazeStillFillsLastAfternoonsLayer() {
        // hourly from midnight: the boundary layer 2 km in the afternoon, 150 m at dawn (06:00); the haze's depth is the 2 km
        let blh = (0..<31).map { h -> Double in
            switch h { case 12...16: return 2000; case 30: return 150; case 0...8: return 200; default: return 600 }
        }
        let pm10 = [Double](repeating: 20, count: 31)
        let h = SkyAirClient.hazeOf(t0: 0, step: 3600, blh: blh, dust: [Double](repeating: 10, count: 31), salt: [Double](repeating: 2, count: 31),
                                    pm10: pm10, pm25: [Double](repeating: 8, count: 31), s: 30 * 3600)!
        XCTAssertEqual(h.depthM!, 2000, accuracy: 0)
        XCTAssertEqual(h.dustShare!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(h.seaSaltShare!, 0.1, accuracy: 1e-9)
        XCTAssertEqual(h.fineShare!, 0.4, accuracy: 1e-9)
        // nothing known: nil
        XCTAssertNil(SkyAirClient.hazeOf(t0: 0, step: 3600, blh: nil, dust: nil, salt: nil, pm10: nil, pm25: nil, s: 0))
    }

    /// Open-Meteo's answers become the haze, asked once per place for a few hours.
    func testClientReadsOpenMeteoAndKeepsIt() async {
        let t0 = 1_797_000_000.0
        let transport = TerrainTilesTests.FakeTransport { url in
            let times = (0..<72).map { t0 + Double($0) * 3600 }
            let body: [String: Any]
            if url.contains("boundary_layer_height") {
                body = ["hourly": ["time": times, "boundary_layer_height": times.map { _ in 1234.0 }]]
            } else {
                body = ["hourly": ["time": times, "dust": times.map { _ in 5.0 }, "sea_salt_aerosol": times.map { _ in NSNull() },
                                   "pm10": times.map { _ in 10.0 }, "pm2_5": times.map { _ in 4.0 }]]
            }
            return HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: body))
        }
        let env = DataEnvironment(transport: transport, now: { t0 * 1000 })
        let at = Date(timeIntervalSince1970: t0 + 30 * 3600)
        let h = await SkyAirClient.at(env, lat: 12.345, lon: 67.891, instant: at)
        XCTAssertEqual(h, SkyAirClient.Haze(depthM: 1234, fineShare: 0.4, dustShare: 0.5, seaSaltShare: nil))
        XCTAssertEqual(transport.count("latitude=12.30&longitude=67.90"), 2)
        _ = await SkyAirClient.at(env, lat: 12.32, lon: 67.88, instant: at)
        XCTAssertEqual(transport.count("/v1/forecast"), 1)
    }
}
