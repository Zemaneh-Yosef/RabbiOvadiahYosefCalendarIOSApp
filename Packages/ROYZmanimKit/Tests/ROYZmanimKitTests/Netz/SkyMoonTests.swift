import XCTest
@testable import ROYZmanimKit

/// The Moon against Astronomy Engine 2.1.19 itself (its Python build, which the Android app's Kotlin one matches): Equator(Moon,
/// of date, aberration) -> Horizon(normal refraction), Illumination's phase angle, the topocentric distance.
final class SkyMoonTests: XCTestCase {
    /// epoch ms, lat, lon, height (m); altitude, azimuth, phase angle (deg), distance (km)
    static let refs: [(Double, Double, Double, Double, Double, Double, Double, Double)] = [
        (1797134400000, 31.778, 35.235, 800.0, -45.590095300013814, 87.22512913393153, 135.16471887796453, 409480.4349863348),
        (1781000000000, 40.0954, -74.2177, 20.0, 46.42485754346157, 145.04627770562033, 102.1687276321541, 375094.9845962697),
        (1767225600000, 51.57, -0.07, 30.0, 52.037989428875925, 241.84183248021623, 34.10889955010246, 355968.75488104956),
        (1700000000000, -33.87, 151.21, 0.0, 28.614604453509237, 102.94375038664442, 160.83652330210668, 378033.4000826193),
        (1735689600000, 55.75, 37.62, 150.0, -56.44522351284661, 36.951186793909805, 166.09529718666957, 387036.56896089274),
        (1800000000000, 69.65, 18.96, 10.0, -0.0742970312111737, 56.34123392851029, 96.20473831099129, 385079.5250107632),
        (1609459200000, 0.0, 0.0, 0.0, 55.979355036341985, 44.884548636262586, 22.168075544232867, 381160.19481592724),
        (1893456000000, -54.8, -68.3, 2000.0, -10.927113292168741, 201.7909179886666, 137.6631266873611, 365743.62622964784),
        (946728000000, 31.0, 35.0, 0.0, -8.443539288049465, 262.13049078099124, 122.666408651873, 403388.5782242418),
        (1795000000000, 31.778, 35.235, 800.0, 4.289657209504739, 102.54789807389115, 78.86008436913325, 392306.04522964184),
    ]

    func testMatchesAstronomyEngine() {
        var worst = (alt: 0.0, az: 0.0, phase: 0.0, km: 0.0)
        for r in Self.refs {
            let m = SkyMoon.at(epochMs: r.0, lat: r.1, lon: r.2, heightM: r.3)
            let dAz = abs(PanoramaView.signedAz(m.azDeg - r.5)) * cos(r.4 * DEG)
            worst = (max(worst.alt, abs(m.altDeg - r.4)), max(worst.az, dAz), max(worst.phase, abs(m.phaseAngleDeg - r.6)),
                     max(worst.km, abs(m.distanceKm - r.7)))
            XCTAssertEqual(m.altDeg, r.4, accuracy: 1e-9, "altitude at \(r.0)")
            XCTAssertEqual(dAz, 0, accuracy: 1e-9, "azimuth at \(r.0)")
            XCTAssertEqual(m.phaseAngleDeg, r.6, accuracy: 1e-9, "phase at \(r.0)")
            XCTAssertEqual(m.distanceKm, r.7, accuracy: 1e-6, "distance at \(r.0)")
        }
        print("SkyMoon worst error vs Astronomy Engine: alt \(worst.alt) deg, az \(worst.az) deg, phase \(worst.phase) deg, distance \(worst.km) km")
    }

    func testDateOverloadAndHeightBelowSea() {
        let a = SkyMoon.at(Date(timeIntervalSince1970: 1_797_134_400), lat: 31.5, lon: 35.4, heightM: -400)
        let b = SkyMoon.at(epochMs: 1_797_134_400_000, lat: 31.5, lon: 35.4, heightM: 0)
        XCTAssertEqual(a, b)
    }
}
