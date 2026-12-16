import Foundation

/// Light pollution (artificial night-sky brightness) from the refraction server's /v1/light-pollution (World Atlas of
/// Artificial Night Sky Brightness, Falchi et al. 2016) (light-pollution-client.js). No answer is not a dark sky: a
/// failure is an error, never 0.
public enum LightPollutionClient {
    /// How long `fetch` waits, in all, for the server to download a place's atlas tile (503 "computing").
    public static let maxWaitS = 60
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
        if let lat = lat, let lon = lon { q.append(("lat", String(format: "%.5f", lat))); q.append(("lon", String(format: "%.5f", lon))) }
        if options.area {
            guard lat != nil, lon != nil else { throw DataError.message("fetchLightPollution with area needs lat/lon") }
            q.append(("area", "auto"))
        } else if let b = options.bbox {
            q.append(("bbox", b.map { String(format: "%.5f", $0) }.joined(separator: ",")))
        } else if lat == nil || lon == nil { throw DataError.message("fetchLightPollution needs lat/lon or a bbox") }
        if let p = options.percentile { q.append(("percentile", p.compactString)) }
        if let v = options.version, !v.isEmpty { q.append(("v", v)) }
        let url = "\(env.serverURL)/v1/light-pollution?\(HorizonClient.query(q))"
        return try await env.memo.value(url) {
            // A place whose atlas tile the server is still downloading is answered 503 {"computing": true, "retryAfterS"}:
            // wait and ask again (joining that download), up to maxWaitS in all.
            var waited = 0
            var r = try await env.get(url, timeout: 60)
            while r.status == 503, let body = try? r.json(), body["computing"]?.bool == true {
                let retryS = body["retryAfterS"]?.number.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? 15
                if waited + retryS > maxWaitS { break }
                try await env.sleep(Double(retryS))
                waited += retryS
                r = try await env.get(url, timeout: 60)
            }
            if !r.ok {
                var msg = "HTTP \(r.status)"
                if let e = (try? r.json())?["error"]?.string { msg = e }
                throw DataError.message("light-pollution request failed: \(msg)")
            }
            return try r.json()
        }
    }
}

enum ServerClients {
    /// The server's AERONET calibration of CAMS at a place (/v1/haze-calibration): the factor, 1 where no station is near.
    static func hazeCalibration(_ env: DataEnvironment, lat: Double, lon: Double) async throws -> Double {
        let r = try await env.get("\(env.serverURL)/v1/haze-calibration?lat=\(String(format: "%.4f", lat))&lon=\(String(format: "%.4f", lon))", timeout: 60)
        if !r.ok { throw DataError.message("HTTP \(r.status)") }
        let j = try r.json()
        guard let f = j["factor"]?.number, f > 0 else { throw DataError.message("no factor in the answer") }
        return f
    }

    /// The climate envelope for a place, or nil (404: the server has no data there).
    static func climateEnvelope(_ env: DataEnvironment, lat: Double, lon: Double) async throws -> (ClimateEnvelope, JSONValue)? {
        let r = try await env.get("\(env.serverURL)/v1/climate-envelope?lat=\(String(format: "%.4f", lat))&lon=\(String(format: "%.4f", lon))", timeout: 8)
        if r.status == 404 { return nil }
        if !r.ok { throw DataError.message("HTTP \(r.status)") }
        let j = try r.json()
        guard ClimateEnvelopeStore.isEnvelope(j), let e = try? j.decode(ClimateEnvelope.self) else { throw DataError.message("unusable answer") }
        return (e, j)
    }
}
