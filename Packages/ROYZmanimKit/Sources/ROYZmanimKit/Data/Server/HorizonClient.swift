import Foundation

/// Terrain horizons for visible sunrise / sunset, from the refraction server's /v1/horizon (horizon-client.js).
/// The set is returned as the server sent it (JSON), for `HorizonReader`.
public enum HorizonClient {
    public struct Options: Sendable {
        public var radiusKm: Double? = nil
        /// [south, west, north, east]
        public var bbox: [Double]? = nil
        public var area = false
        public var gridM: Double? = nil
        public var eyeM: Double? = nil
        public var heightM: Double? = nil
        public var minKm: Double? = nil
        public var moon = false
        public var outline = false
        public var version: String? = nil
        /// False: without the base level's candidates, for a caller that has the person's own (`fetchBase`): the set then says
        /// `baseLeftOut`. A server without this sends them all the same.
        public var base = true
        /// With `base` false: a spot's profile only for the event it is kept for (`HorizonSet.eventSpots`), the other empty.
        public var needed = false
        /// Where the server is computing this place again after a change of its method: the horizon from before it, at once, which
        /// then says `outdated`.
        public var stale = false
        /// Only the directions the Sun passes on these dates (inclusive), for a place's first visit; the set's `window` repeats them.
        public var days: HorizonWindow? = nil
        public init(area: Bool = false, moon: Bool = false, outline: Bool = false, version: String? = nil) {
            self.area = area; self.moon = moon; self.outline = outline; self.version = version
        }
    }

    /// A horizon's terrain, as /v1/terrain-version gives it (`TerrainVersion`).
    public struct TerrainVersion: Equatable, Sendable {
        public var fine: String?
        public var layers: String?
        public var algo: Double?
        public var base: String?
        /// Which outline an official area's spots were looked for inside.
        public var boundary: String?
        public init(fine: String?, layers: String?, algo: Double?, base: String?, boundary: String? = nil) {
            self.fine = fine; self.layers = layers; self.algo = algo; self.base = base; self.boundary = boundary
        }
        init(json j: JSONValue) {
            fine = j["fine"]?.string; layers = j["layers"]?.string; algo = j["algo"]?.number; base = j["base"]?.string
            boundary = j["boundary"]?.string
        }
    }

    /// URLSearchParams in insertion order, encoded as `application/x-www-form-urlencoded` (as the site's `${q}`).
    static func formEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(UnicodeScalar(b)))
            case UInt8(ascii: " "): out.append("+")
            default: out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    static func query(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
    }

    static func horizonQuery(_ lat: Double?, _ lon: Double?, _ o: Options) throws -> [(String, String)] {
        var q: [(String, String)] = []
        if let lat = lat, let lon = lon { q.append(("lat", jsFixed(lat, 6))); q.append(("lon", jsFixed(lon, 6))) }
        if o.area {
            guard lat != nil, lon != nil else { throw DataError.message("fetchHorizon with area needs lat/lon") }
            q.append(("area", "auto"))
        } else if let b = o.bbox {
            q.append(("bbox", b.map { String(format: "%.6f", $0) }.joined(separator: ",")))
        } else if lat == nil || lon == nil { throw DataError.message("fetchHorizon needs lat/lon or a bbox") }
        if let r = o.radiusKm, r != 0 { q.append(("radius_km", r.compactString)) }
        if let g = o.gridM { q.append(("grid_m", g.compactString)) }
        if let e = o.eyeM { q.append(("eye", e.compactString)) }
        if let h = o.heightM { q.append(("height", h.compactString)) }
        if let m = o.minKm { q.append(("min_km", m.compactString)) }
        if o.moon { q.append(("moon", "1")) }
        if o.outline { q.append(("outline", "1")) }
        if let v = o.version, !v.isEmpty { q.append(("v", v)) }
        return q
    }

    /// A horizon set (`fetchHorizon`); askers of one URL at the same time share a request.
    public static func fetchHorizon(_ env: DataEnvironment, lat: Double?, lon: Double?, options: Options = Options()) async throws -> Data {
        var q = try horizonQuery(lat, lon, options)
        q.append(("packed", "1"))
        if !options.base { q.append(("base", "0")) }
        if options.needed { q.append(("needed", "1")) }
        if options.stale { q.append(("stale", "1")) }
        if let d = options.days { q.append(("from", d.from)); q.append(("to", d.to)) }
        let url = "\(env.serverURL)/v1/horizon?\(query(q))"
        return try await env.memo.value(url) { try await get(env, url, what: "horizon").body }
    }

    /// The base level's candidates for one place and one eye `heightM` above sea level (/v1/base), with no horizon: a set with one
    /// point (`height` the eye asked for, `ground` the ground there) whose sunrise / sunset entries, every 0.5 degrees over 0-180
    /// and 180-360, carry only their `baseCandidates`. The first request near a place can fail with HorizonPendingError while the
    /// server builds the base surface (seconds). `version`: the base settings, so another's cached answer isn't used.
    static func fetchBase(_ env: DataEnvironment, lat: Double, lon: Double, heightM: Double, version: String?) async throws -> JSONValue {
        var o = Options(version: version)
        o.heightM = heightM
        let url = "\(env.serverURL)/v1/base?\(query(try horizonQuery(lat, lon, o)))"
        return try await env.memo.value(url) { try await getJSON(env, url, what: "base level") }
    }

    /// The official area (neighbourhood, village, city) containing the point (`fetchHorizonForArea`).
    public static func fetchHorizonForArea(_ env: DataEnvironment, lat: Double, lon: Double, options: Options = Options()) async throws -> Data {
        var o = options
        o.area = true
        return try await fetchHorizon(env, lat: lat, lon: lon, options: o)
    }

    /// What the server would build a horizon with this query from, without computing it (/v1/terrain-version).
    public static func fetchTerrainVersion(_ env: DataEnvironment, lat: Double?, lon: Double?, options: Options = Options()) async throws -> TerrainVersion {
        var o = options
        o.version = nil
        o.outline = false
        let url = "\(env.serverURL)/v1/terrain-version?\(query(try horizonQuery(lat, lon, o)))"
        return TerrainVersion(json: try await getJSON(env, url, what: "terrain version"))
    }

    /// The terrain a horizon set was built from.
    public static func terrainOf(_ set: JSONValue?) -> TerrainVersion {
        let t = set?["terrain"]
        let fine = t?["fine"]
        let fineV: String? = (fine?.truthy ?? false) ? (fine?["version"]?.string ?? fine?["signature"]?.string) : nil
        return TerrainVersion(fine: fineV, layers: t?["layers"]?.string,
                              algo: t?["algo"]?.number ?? 1, base: t?["base"]?.string, boundary: t?["boundary"]?.string)
    }

    public static func sameTerrain(_ a: TerrainVersion, _ b: TerrainVersion) -> Bool {
        a.fine == b.fine && a.layers == b.layers && (a.algo ?? 1) == (b.algo ?? 1) && a.base == b.base && a.boundary == b.boundary
    }

    /// Whether a point lies in an area: inside its outline where it has one (even-odd over each polygon's rings),
    /// else inside its bounding box (`areaContains`).
    public static func areaContains(_ area: JSONValue, lat: Double, lon: Double) -> Bool {
        let b = area["bbox"]?.array?.map { $0.number ?? .nan }
        if let b = b, b.count == 4, !(lat >= b[0] && lat <= b[2] && lon >= b[1] && lon <= b[3]) { return false }
        guard let polys = area["polygons"]?.array, !polys.isEmpty else { return b?.count == 4 }
        return polys.contains { poly in
            var inside = false
            for ringV in poly.array ?? [] {
                let r = ringV.array?.map { $0.number ?? .nan } ?? []
                guard r.count >= 2 else { continue }
                var j = r.count - 2
                var i = 0
                while i < r.count {
                    let xi = r[i], yi = r[i + 1], xj = r[j], yj = r[j + 1]
                    if (yi > lat) != (yj > lat) && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi { inside.toggle() }
                    j = i
                    i += 2
                }
            }
            return inside
        }
    }

    static func getJSON(_ env: DataEnvironment, _ url: String, what: String) async throws -> JSONValue {
        try await get(env, url, what: what).json()
    }

    private static func get(_ env: DataEnvironment, _ url: String, what: String) async throws -> HTTPResponse {
        let r = try await env.get(url, timeout: 60)
        if !r.ok {
            var msg = "HTTP \(r.status)"
            let body = try? r.json()
            if let e = body?["error"]?.string { msg = e }
            if r.status == 503, body?["computing"]?.truthy == true {
                let ra = body?["retryAfterS"]?.number ?? 0
                let eta = body?["etaS"]?.number ?? 0
                throw HorizonPendingError(message: "\(what): \(msg)", retryAfterS: ra > 0 ? ra : 15, etaS: eta > 0 ? eta : nil)
            }
            throw ServerHTTPError(status: r.status, message: "\(what) request failed: \(msg)")
        }
        return r
    }
}

/// A place's first horizon, still being computed on the server (HTTP 503 with `computing`): ask again after
/// `retryAfterS` seconds; the request joins the same computation.
/// The refraction server answered with an error status (the same text as before in the notes): it was reached when the
/// status is below 500.
public struct ServerHTTPError: Error, LocalizedError {
    public let status: Int
    public let message: String
    public var errorDescription: String? { message }
}

public struct HorizonPendingError: Error, LocalizedError {
    public let message: String
    public let retryAfterS: Double
    public let etaS: Double?
    public var errorDescription: String? { message }
}
