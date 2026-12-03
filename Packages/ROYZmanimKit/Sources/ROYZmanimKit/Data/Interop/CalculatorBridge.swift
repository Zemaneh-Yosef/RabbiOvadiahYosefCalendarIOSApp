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

    /// Why a horizon set from the server (as JSON) cannot be this location's terrain, or nil (`horizonProblem`).
    static func horizonProblem(_ set: JSONValue, lat: Double, lon: Double) -> String? {
        guard set.object != nil, let typed = try? set.decode(HorizonSet.self) else { return "not a horizon" }
        return AtmosphereGuard.horizonProblem(typed, lat, lon)
    }
}

enum DataSunsetAir {
    static func correctPath(_ path: [PathProfile], _ model: String) -> [PathProfile] { SunsetAir.correctPath(path, model: model) }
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
