import Foundation

/// Light pollution (artificial night-sky brightness) from the refraction server's /v1/light-pollution (World Atlas of
/// Artificial Night Sky Brightness, Falchi et al. 2016) (light-pollution-client.js). No answer is not a dark sky: a
/// failure is an error, never 0.
public enum LightPollutionClient {
    public struct Options: Sendable {
        public var area = false
        public var bbox: [Double]? = nil
        public var percentile: Double? = nil
        public var version: String? = nil
        public init(area: Bool = false, bbox: [Double]? = nil, percentile: Double? = nil, version: String? = nil) {
            self.area = area; self.bbox = bbox; self.percentile = percentile; self.version = version
        }
    }

    /// The server's answer as it came (`LightPollution`: blpCdM2, artificialMcdM2, pixel, ...).
    public static func fetch(_ env: DataEnvironment, lat: Double?, lon: Double?, options: Options = Options()) async throws -> JSONValue {
        var q: [(String, String)] = []
        if let lat = lat, let lon = lon { q.append(("lat", JSFormat.toFixed(lat, 5))); q.append(("lon", JSFormat.toFixed(lon, 5))) }
        if options.area {
            guard lat != nil, lon != nil else { throw DataError.message("fetchLightPollution with area needs lat/lon") }
            q.append(("area", "auto"))
        } else if let b = options.bbox {
            q.append(("bbox", b.map { JSFormat.toFixed($0, 5) }.joined(separator: ",")))
        } else if lat == nil || lon == nil { throw DataError.message("fetchLightPollution needs lat/lon or a bbox") }
        if let p = options.percentile { q.append(("percentile", JSFormat.string(p))) }
        if let v = options.version, !v.isEmpty { q.append(("v", v)) }
        let url = "\(env.serverURL)/v1/light-pollution?\(HorizonClient.query(q))"
        return try await env.memo.value(url) {
            let r = try await env.get(url, timeout: 60)
            if !r.ok {
                var msg = "HTTP \(r.status)"
                if let e = (try? r.json())?["error"]?.string { msg = e }
                throw DataError.message("light-pollution request failed: \(msg)")
            }
            return try r.json()
        }
    }
}

/// The refraction server's climate envelope (/v1/climate-envelope): per 5 degree cell and month, the lowest and highest
/// near-surface air in NOAA's 1991-2020 means. The guardrails' anomaly check reads it where the place's normals did not
/// download (climate-envelope.js); this holds what was loaded.
final class DataClimateEnvelopes: @unchecked Sendable {
    public static let shared = DataClimateEnvelopes()
    static let res = 5.0
    private let lock = NSLock()
    private var loaded: [String: ClimateEnvelope] = [:]

    /// The id of the cell holding a place (the server's 5 degree grid): "south,west".
    public static func cellId(_ lat: Double, _ lon: Double) -> String {
        let south = -90 + res * min(180 / res - 1, ((lat + 90) / res).rounded(.down))
        let n = 360 / res
        let west = -180 + res * jsMod(jsMod(((lon + 180) / res).rounded(.down), n) + n, n)
        return "\(JSFormat.string(south)),\(JSFormat.string(west))"
    }

    /// Whether an answer is a usable envelope (`isClimateEnvelope`).
    public static func isEnvelope(_ e: JSONValue?) -> Bool {
        guard let e = e else { return false }
        let ok: (JSONValue?) -> [Double]? = { a in
            guard let arr = a?.array, arr.count == 12 else { return nil }
            let v = arr.compactMap { $0.number }
            return v.count == 12 ? v : nil
        }
        guard e["cell"]?["south"]?.number != nil, e["cell"]?["west"]?.number != nil, e["cell"]?["res"]?.number == res,
              let mn = ok(e["seaLevelC"]?["min"]), let mx = ok(e["seaLevelC"]?["max"]), e["lapseKPerM"]?.number != nil
        else { return false }
        return zip(mn, mx).allSatisfy { $0 <= $1 }
    }

    /// Hold an envelope for its cell.
    public func set(_ e: ClimateEnvelope) {
        lock.lock(); defer { lock.unlock() }
        loaded["\(JSFormat.string(e.cell.south)),\(JSFormat.string(e.cell.west))"] = e
    }

    /// [lo, hi] (C) at height h (m) for a place and month (1...12), widened by the neighbouring months, or nil when
    /// its cell's envelope isn't loaded (`envelopeAt`).
    public func envelope(at lat: Double, _ lon: Double, month: Int, heightM h: Double) -> (Double, Double)? {
        guard lat.isFinite, lon.isFinite else { return nil }
        lock.lock(); let e = loaded[Self.cellId(lat, lon)]; lock.unlock()
        guard let e = e else { return nil }
        var lo = Double.infinity, hi = -Double.infinity
        for m in [month - 2, month - 1, month] {
            let k = (m + 12) % 12
            lo = min(lo, e.seaLevelC.min[k]); hi = max(hi, e.seaLevelC.max[k])
        }
        let drop = e.lapseKPerM * (h.isFinite ? h : 0)
        return (lo - drop, hi - drop)
    }
}

enum ServerClients {
    /// The server's AERONET calibration of CAMS at a place (/v1/haze-calibration): the factor, 1 where no station is near.
    static func hazeCalibration(_ env: DataEnvironment, lat: Double, lon: Double) async throws -> Double {
        let r = try await env.get("\(env.serverURL)/v1/haze-calibration?lat=\(JSFormat.toFixed(lat, 4))&lon=\(JSFormat.toFixed(lon, 4))", timeout: 60)
        if !r.ok { throw DataError.message("HTTP \(r.status)") }
        let j = try r.json()
        guard let f = j["factor"]?.number, f > 0 else { throw DataError.message("no factor in the answer") }
        return f
    }

    /// The climate envelope for a place, or nil (404: the server has no data there).
    static func climateEnvelope(_ env: DataEnvironment, lat: Double, lon: Double) async throws -> (ClimateEnvelope, JSONValue)? {
        let r = try await env.get("\(env.serverURL)/v1/climate-envelope?lat=\(JSFormat.toFixed(lat, 4))&lon=\(JSFormat.toFixed(lon, 4))", timeout: 8)
        if r.status == 404 { return nil }
        if !r.ok { throw DataError.message("HTTP \(r.status)") }
        let j = try r.json()
        guard DataClimateEnvelopes.isEnvelope(j), let e = try? j.decode(ClimateEnvelope.self) else { throw DataError.message("unusable answer") }
        return (e, j)
    }
}
