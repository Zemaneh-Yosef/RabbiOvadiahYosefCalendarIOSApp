import Foundation

// What refraction-data.js composes its providers with, from the calculator port (Sources/ROYZmanimKit/Astro):
// atmosphere-guard.js (AtmosphereGuard), sunset-air.js (SunsetAir), chainProviders / monthlyClimate
// (ChainedAtmosphereProvider / MonthlyClimateProvider) and climate-envelope.js (ClimateEnvelopeStore). Thin names
// for the data layer's call sites.

/// `{ start, end, value }`: an hourly value held over its hour (epoch ms).
typealias Interval = AtmosphereGuard.SeriesValue

enum DataGuard {
    static func pathProblem(_ path: [PathProfile]) -> String? { AtmosphereGuard.pathProblem(path) }
    static func plausibleAod(_ v: Double?) -> Double? { AtmosphereGuard.plausibleAod(v) }
    static func cleanSeries(_ series: [Interval], _ kind: AtmosphereGuard.SeriesKind, source: String) -> [Interval] {
        AtmosphereGuard.cleanSeries(series, kind, source: source)
    }

}

enum DataSunsetAir {
    static func correctPath(_ path: [PathProfile], _ model: String, waterShares: [Double]? = nil) -> [PathProfile] {
        SunsetAir.correctPath(path, model: model, waterShares: waterShares)
    }
}

enum DataProviders {
    static func monthlyClimate(_ n: ClimateNormals) -> AtmosphereProvider? { MonthlyClimateProvider(n) }
    static func chain(_ providers: [AtmosphereProvider?]) -> AtmosphereProvider { ChainedAtmosphereProvider(providers) }
}

extension ClimateEnvelopeStore {
    /// Whether a server answer is a usable envelope (`isClimateEnvelope`).
    static func isEnvelope(_ j: JSONValue?) -> Bool {
        guard let j = j, let e = try? j.decode(ClimateEnvelope.self) else { return false }
        return isValid(e)
    }
}
