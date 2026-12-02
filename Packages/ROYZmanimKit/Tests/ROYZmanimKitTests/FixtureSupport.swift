import Foundation
import XCTest
import KosherSwift
@testable import ROYZmanimKit

/// A loosely typed view of fixture JSON (written by Fixtures/generate/generate-astro.mjs; NaN is null).
/// Parsed with JSONDecoder: JSONSerialization on Linux misreads some 17-digit numbers by an ulp.
struct J {
    let v: JSONValue?
    init(_ v: JSONValue?) { if case .null? = v { self.v = nil } else { self.v = v } }

    subscript(_ k: String) -> J { if case .object(let o)? = v { return J(o[k]) }; return J(nil) }
    subscript(_ i: Int) -> J { if case .array(let a)? = v, i < a.count { return J(a[i]) }; return J(nil) }
    var array: [J] { if case .array(let a)? = v { return a.map { J($0) } }; return [] }
    var isNull: Bool { v == nil }
    /// A number; NaN for null / missing.
    var d: Double { dOpt ?? .nan }
    var dOpt: Double? { if case .number(let n)? = v { return n }; return nil }
    var i: Int { Int(d) }
    var s: String { sOpt ?? "" }
    var sOpt: String? { if case .string(let x)? = v { return x }; return nil }
    var b: Bool { bOpt ?? false }
    var bOpt: Bool? { if case .bool(let x)? = v { return x }; return nil }
    var doubles: [Double] { array.map { $0.d } }

    /// Decode this value as a Codable type (via JSON).
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v ?? .null))
    }
}

enum Fixtures {
    static func url(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    }
    static func data(_ name: String) -> Data { try! Data(contentsOf: url(name)) }
    static func json(_ name: String) -> J { J(try! JSONDecoder().decode(JSONValue.self, from: data(name))) }
    static func horizon(_ name: String) -> HorizonSet { try! JSONDecoder().decode(HorizonSet.self, from: data(name)) }
}

/// Largest deviations seen, by category, printed when the process ends (for the report).
final class Deviations {
    static let shared: Deviations = {
        atexit { print("Largest deviations from the website (fixture units):\n" + Deviations.shared.summary()) }
        return Deviations()
    }()
    private let lock = NSLock()
    private var max: [String: (Double, String)] = [:]

    func note(_ category: String, _ dev: Double, _ what: @autoclosure () -> String) {
        lock.lock(); defer { lock.unlock() }
        if dev > (max[category]?.0 ?? -1) { max[category] = (dev, what()) }
    }

    func summary() -> String {
        lock.lock(); defer { lock.unlock() }
        return max.keys.sorted().map { "  \($0): \(max[$0]!.0)  (\(max[$0]!.1))" }.joined(separator: "\n")
    }
}

extension XCTestCase {
    /// Equal within tol, NaN equal to NaN (null in the fixture). Notes the deviation under category.
    func assertClose(_ actual: Double, _ expected: Double, _ tol: Double, _ category: String, _ what: @autoclosure () -> String,
                     file: StaticString = #filePath, line: UInt = #line) {
        if expected.isNaN || actual.isNaN {
            XCTAssertTrue(expected.isNaN && actual.isNaN, "\(category) \(what()): expected \(expected), got \(actual)", file: file, line: line)
            return
        }
        let dev = abs(actual - expected)
        Deviations.shared.note(category, dev, what())
        XCTAssertLessThanOrEqual(dev, tol, "\(category) \(what()): expected \(expected), got \(actual)", file: file, line: line)
    }
}

/// Shared builders mirroring the generator's.
enum TestAir {
    static let normalsJerusalem = ClimateNormals(minC: [6.4, 6.6, 8.6, 11.8, 15, 17.4, 19, 19.2, 18, 15.6, 11.8, 8.2],
                                                 meanC: [9.6, 10.3, 12.9, 16.7, 20.3, 22.5, 23.9, 24.1, 23, 20.6, 15.8, 11.4], heightM: 760)

    /// The generator's named air, from the specs it wrote into astro-primitives.json (paths) and the fixed ones.
    static func provider(_ name: String) -> AtmosphereProvider? {
        switch name {
        case "standard": return nil
        case "normals": return MonthlyClimateProvider(normalsJerusalem)
        default:
            let spec = specs[name]!
            return ClosureAtmosphereProvider { _, _, _ in spec }
        }
    }

    static let specs: [String: AtmosphereSpec] = {
        let prim = Fixtures.json("astro-primitives.json")
        func path(_ name: String) -> [PathProfile] {
            let p = prim["paths"].array.first { $0["name"].s == name }!
            return try! p["profiles"].decode([PathProfile].self)
        }
        return [
            "cold": .surface(temperatureC: -20),
            "hot": .surface(temperatureC: 40, pressureMb: 1000),
            "highPressure": .surface(temperatureC: 10, pressureMb: 1040, heightM: 0),
            "atHeight": .surface(temperatureC: 15, heightM: 800),
            "humid": .surface(temperatureC: 28, heightM: 0, dewPointC: 24),
            "inversion": .path(path("inversion")),
            "warmPath": .path(path("warm"), key: "warm-path"),
        ]
    }()

    static func geo(_ p: J, elevation: Double? = nil) -> GeoLocation {
        GeoLocation(locationName: p["name"].s, latitude: p["lat"].d, longitude: p["lon"].d, elevation: elevation ?? p["elevation"].d,
                    timeZone: TimeZone(identifier: p["tz"].s)!)
    }

    static func calc(_ geo: GeoLocation, _ air: String, _ settings: J = J(nil)) -> ROYSPACalculator {
        let c = ROYSPACalculator()
        c.configureForLocation(geo)
        c.setAtmosphereProvider(provider(air))
        if settings["humidity"].b { c.setHumidity(true) }
        if settings["seaSurfaceLayer"].b { c.setSeaSurfaceLayer(true) }
        if settings["realHeights"].bOpt == false { c.setRefractionAtRealHeights(false) }
        if settings["inversionRamp"].bOpt == false { c.setInversionRamp(false) }
        if settings["terrainRays"].bOpt == false { c.setTerrainRayTracing(false) }
        if let m = settings["terrainImages"].sOpt { c.setTerrainImageSearch(TerrainImageSearch(rawValue: m)!) }
        return c
    }

    static func date(_ s: String) -> LocalDate { PlainDate(string: s)!.localDate }
}
