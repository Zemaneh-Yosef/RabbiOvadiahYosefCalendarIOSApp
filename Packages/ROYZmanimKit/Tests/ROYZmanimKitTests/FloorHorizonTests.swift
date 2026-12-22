import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// The lowest surface around a high place (a valley, the sea) as its horizon only where that surface is known to reach the horizon:
/// the website's testFloorHorizon, its numbers (with the default Earth radius, as there).
final class FloorHorizonTests: XCTestCase {
    private struct OneSpec: AtmosphereProvider {
        let spec: AtmosphereSpec
        func atmosphere(on date: PlainDate, event: SolarEvent, at place: ProviderPlace?) -> AtmosphereSpec? { spec }
    }

    private static let traced: AtmosphereProvider = {
        let levels = stride(from: 0.0, through: 3000, by: 100).map { h in
            ProfileLevel(h: h, t: 15 - 0.0065 * h, p: 1013.25 * pow(1 - 0.0065 * h / 288.15, 5.25588))
        }
        return OneSpec(spec: AtmosphereSpec(path: [0.0, 50, 100, 150].map { PathProfile(distanceKm: $0, levels: levels) }, key: "floor-test"))
    }()
    private static let airs: [String: AtmosphereProvider?] = [
        "standard": nil,
        "normals": DataProviders.monthlyClimate(ClimateNormals(minC: [2, 3, 5, 10, 13, 16, 19, 20, 18, 16, 10, 5],
                                                                meanC: [8, 9, 11, 16, 20, 22, 24, 24, 23, 20, 15, 10])),
        "traced": traced,
    ]

    /// The horizon's apparent altitude and the Sun's threshold toward azimuth 250, with one ridge in every direction.
    private func horizon(_ lat: Double, _ lon: Double, eye: Double, ground: Double, km: Double, m: Double, floor: Double, _ air: String) -> (Double, Double) {
        let geo = GeoLocation(locationName: "t", latitude: lat, longitude: lon, elevation: eye, timeZone: TimeZone(identifier: "UTC")!)
        let calc = ROYSPACalculator()
        calc.setAtmosphereProvider(Self.airs[air]!)
        let profile = (0...40).map { HorizonPoint(azimuthDeg: 240 + Double($0) * 0.5, distanceKm: km, heightM: m, floorM: floor) }
        let t = calc.getHorizonThresholds(PlainDate(string: "2027-01-21")!.localDate, geo, profile, .sunset, ObserverHeight(heightM: eye, groundM: ground, nearM: 1000))
        let i = t.azimuthDeg.firstIndex { abs($0 - 250) < 1e-9 }!
        return (t.apparentDeg[i], t.thresholdDeg[i])
    }

    func testAValleyBehindANearRidgeIsNotTheHorizon() {
        for air in Self.airs.keys {
            func at(_ km: Double, _ m: Double, _ floor: Double) -> Double {
                horizon(31.8328, 35.1801, eye: 903.4, ground: 881.7, km: km, m: m, floor: floor, air).0
            }
            let valley = at(5.022, 844.6, 693.8), plain = at(60, 693.8, 693.8)
            XCTAssertEqual(valley, at(5.022, 844.6, 0), accuracy: 1e-6, "\(air): the valley's floor isn't seen past the ridge")
            XCTAssertLessThan(valley, plain - 0.2, air)
            if air == "standard" {
                XCTAssertEqual(valley, -0.6897, accuracy: 1e-4)
                XCTAssertEqual(plain, -0.4260, accuracy: 1e-4)
            }
        }
    }

    func testALakeIsTheHorizonBeforeItsFarShore() {
        for air in Self.airs.keys {
            func at(_ m: Double) -> Double { horizon(41.88, -87.615, eye: 500, ground: 175.6, km: 90, m: m, floor: 176, air).0 }
            XCTAssertEqual(at(200), at(176), accuracy: 1e-3, air)
            if air == "standard" { XCTAssertEqual(at(200), -0.5279, accuracy: 1e-4) }
        }
    }

    func testAHillUnderTheSeaHorizonChangesNothing() {
        for (air, want) in ["standard": -2.0514, "normals": -1.9934, "traced": -2.0151] {
            let hill = horizon(34.2263, -118.0656, eye: 1739, ground: 1732, km: 67, m: 400, floor: 0, air)
            let sea = horizon(34.2263, -118.0656, eye: 1739, ground: 1732, km: 160, m: 0, floor: 0, air)
            XCTAssertEqual(hill.0, sea.0, accuracy: 1e-6, air)
            XCTAssertEqual(hill.1, sea.1, accuracy: 1e-6, air)
            XCTAssertEqual(hill.1, want, accuracy: 1e-4, air)
        }
    }
}
