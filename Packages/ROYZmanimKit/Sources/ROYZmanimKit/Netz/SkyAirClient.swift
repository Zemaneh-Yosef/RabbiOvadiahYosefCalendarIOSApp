// SkyAirClient.swift — what the haze at a sunrise is made of and how high it reaches, from Open-Meteo (the Android app's
// classes/netz/SkyAirClient.kt, commit efee2b7).

import Foundation

/// What the haze at a sunrise is made of and how high it reaches, for the drawn sky (`SkyAir`): from Open-Meteo's forecast
/// (the boundary layer's height, ECMWF / GFS) and its air-quality forecast (CAMS global: dust, sea salt, PM2.5 and PM10 near
/// the ground). Yesterday to two days ahead; other dates get nothing (the sky then takes typical haze).
///
/// The haze's depth is the deepest the boundary layer was in the 18 hours before (the last afternoon's): at dawn the layer
/// the ground has cooled is shallow, but the haze stirred up the day before still fills the air above it (the residual
/// layer) until the morning's sun mixes it again.
///
/// Kept a few hours per place (to ~10 km), so opening the screen again does not ask again.
public enum SkyAirClient {
    static let forecastURL = "https://api.open-meteo.com/v1/forecast"
    static let aqURL = "https://air-quality-api.open-meteo.com/v1/air-quality"
    static let keepMs = 3 * 3600_000.0
    static let residualS = 18 * 3600.0
    /// below this much PM10 (ug/m^3) near the ground its make-up says little
    static let minPM10 = 2.0

    /// depthM: how high the haze is mixed (m); the shares as in `SkyAir`. Any may be nil.
    public struct Haze: Hashable, Sendable {
        public var depthM: Double?
        public var fineShare: Double?
        public var dustShare: Double?
        public var seaSaltShare: Double?
        public init(depthM: Double?, fineShare: Double?, dustShare: Double?, seaSaltShare: Double?) {
            self.depthM = depthM; self.fineShare = fineShare; self.dustShare = dustShare; self.seaSaltShare = seaSaltShare
        }
    }

    /// Hourly values from t0 (unix s) every step s; NaN for missing.
    struct Hourly: Sendable {
        let t0: Double, step: Double, series: [String: [Double]]
        var size: Int { series.values.first?.count ?? 0 }
        func index(_ s: Double) -> Int? {
            let i = (s - t0) / step
            return i < -0.5 || i > Double(size) - 0.5 ? nil : Int(roundHalfUp(i))
        }
    }

    struct Entry: Sendable { let at: Double; let blh: Hourly?; let aq: Hourly? }

    actor Cache {
        var entries: [String: Entry] = [:]
        var loading: [String: Task<Entry, Never>] = [:]
        /// The place's entry while fresh, else fetched once however many ask meanwhile.
        func entry(_ key: String, now: Double, _ fetch: @escaping @Sendable () async -> Entry) async -> Entry {
            if let e = entries[key], now - e.at < SkyAirClient.keepMs { return e }
            if let t = loading[key] { return await t.value }
            let t = Task { await fetch() }
            loading[key] = t
            let e = await t.value
            entries[key] = e
            loading[key] = nil
            return e
        }
    }
    static let cache = Cache()

    static func f2(_ x: Double) -> String { String(format: "%.2f", x) }

    static func hourly(_ j: JSONValue, _ vars: [String]) -> Hourly? {
        guard let h = j["hourly"], let times = h["time"]?.array, times.count >= 2,
              let t0 = times[0].number, let t1 = times[1].number else { return nil }
        var m: [String: [Double]] = [:]
        for v in vars {
            let a = h[v]?.numbers ?? []
            m[v] = (0..<times.count).map { $0 < a.count ? (a[$0] ?? .nan) : .nan }
        }
        return Hourly(t0: t0, step: t1 - t0, series: m)
    }

    static func fetch(_ env: DataEnvironment, _ lat: Double, _ lon: Double) async -> Entry {
        let q = "latitude=\(f2(lat))&longitude=\(f2(lon))&past_days=1&forecast_days=3&timeformat=unixtime&timezone=GMT"
        let aqVars = ["dust", "sea_salt_aerosol", "pm10", "pm2_5"]
        // the two forecasts at once
        async let blh: Hourly? = {
            guard let j = try? await env.openMeteoJSON("\(forecastURL)?\(q)&hourly=boundary_layer_height", retries: 1, timeout: 20) else { return nil }
            return hourly(j, ["boundary_layer_height"])
        }()
        async let aq: Hourly? = {
            guard let j = try? await env.openMeteoJSON("\(aqURL)?\(q)&hourly=\(aqVars.joined(separator: ","))", retries: 1, timeout: 20) else { return nil }
            return hourly(j, aqVars)
        }()
        return Entry(at: env.now(), blh: await blh, aq: await aq)
    }

    /// The haze at a place at an instant, or nil when nothing is known (no connection, or a date the forecast doesn't
    /// cover). Asks Open-Meteo at most once per ~10 km every three hours.
    public static func at(_ env: DataEnvironment, lat: Double, lon: Double, instant: Date) async -> Haze? {
        let la = roundHalfUp(lat * 10) / 10, lo = roundHalfUp(lon * 10) / 10
        let key = "\(f2(la)),\(f2(lo))"
        let e = await cache.entry(key, now: env.now()) { await fetch(env, la, lo) }
        return haze(e.blh, e.aq, (instant.timeIntervalSince1970).rounded(.down))
    }

    /// Starts fetching a place's forecasts (if not kept already), so that `at` finds them when it is asked.
    public static func prefetch(_ env: DataEnvironment, lat: Double, lon: Double) {
        Task.detached(priority: .utility) { _ = await at(env, lat: lat, lon: lon, instant: Date(timeIntervalSince1970: env.now() / 1000)) }
    }

    static func haze(_ blh: Hourly?, _ aq: Hourly?, _ s: Double) -> Haze? {
        var depth: Double? = nil
        if let b = blh, let v = b.series["boundary_layer_height"] {
            var best = Double.nan
            for i in 0..<b.size {
                let t = b.t0 + Double(i) * b.step
                if t >= s - residualS && t <= s && v[i].isFinite { best = best.isNaN ? v[i] : max(best, v[i]) }
            }
            if best.isFinite && best > 0 { depth = best }
        }
        var fine: Double? = nil, dust: Double? = nil, salt: Double? = nil
        if let aq = aq, let i = aq.index(s) {
            let pm10 = aq.series["pm10"]![i]
            if pm10.isFinite && pm10 >= minPM10 {
                if let x = aq.series["pm2_5"]?[i], x.isFinite { fine = max(0, min(1, x / pm10)) }
                if let x = aq.series["dust"]?[i], x.isFinite { dust = max(0, min(1, x / pm10)) }
                if let x = aq.series["sea_salt_aerosol"]?[i], x.isFinite { salt = max(0, min(1, x / pm10)) }
            }
        }
        if depth == nil && fine == nil && dust == nil && salt == nil { return nil }
        return Haze(depthM: depth, fineShare: fine, dustShare: dust, seaSaltShare: salt)
    }

    /// For tests: the haze from given hourly values (t0, step in seconds; NaN for missing).
    static func hazeOf(t0: Double, step: Double, blh: [Double]?, dust: [Double]?, salt: [Double]?, pm10: [Double]?, pm25: [Double]?,
                       s: Double) -> Haze? {
        guard let n = [blh, dust, salt, pm10, pm25].compactMap({ $0 }).first?.count else { return nil }
        func or(_ a: [Double]?) -> [Double] { a ?? [Double](repeating: .nan, count: n) }
        let b = blh.map { Hourly(t0: t0, step: step, series: ["boundary_layer_height": $0]) }
        let q = pm10.map { Hourly(t0: t0, step: step, series: ["dust": or(dust), "sea_salt_aerosol": or(salt), "pm10": $0, "pm2_5": or(pm25)]) }
        return haze(b, q, s)
    }
}
